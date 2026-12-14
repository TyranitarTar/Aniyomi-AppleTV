import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct PlaybackView: View {
    let videos: [Playback]
    let close: () -> Void
    var startAt: Double = 0
    var progress: ((Double, Double?, Bool) -> Void)?
    var ended: (() -> Void)?
    @State private var selectedStream = 0
    @State private var revision = 0
    @State private var failure: String?
    @FocusState private var recoveryFocused: Bool

    var body: some View {
        ZStack {
            NativePlayer(videos: videos, selectedStream: $selectedStream, revision: revision,
                         failure: $failure, close: close, startAt: startAt, progress: progress, ended: ended)
                .ignoresSafeArea()

            if let failure {
                VStack(spacing: 28) {
                    Text("Playback unavailable").font(.title)
                    Text(failure).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack(spacing: 24) {
                        if videos.count > 1 {
                            Button("Try Another Stream") {
                                self.failure = nil
                                selectedStream = (selectedStream + 1) % videos.count
                            }
                            .buttonStyle(.borderedProminent)
                            .focused($recoveryFocused)
                            Button("Retry", action: retry)
                        } else {
                            Button("Retry", action: retry)
                                .buttonStyle(.borderedProminent)
                                .focused($recoveryFocused)
                        }
                        Button("Close", action: close)
                    }
                }
                .padding(56)
                .frame(maxWidth: 1000)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                .focusSection()
                .onAppear { recoveryFocused = true }
            }
        }
        .background(.black)
        .onExitCommand(perform: close)
    }

    private func retry() {
        failure = nil
        revision += 1
    }
}

private struct NativePlayer: UIViewControllerRepresentable {
    let videos: [Playback]
    @Binding var selectedStream: Int
    let revision: Int
    @Binding var failure: String?
    let close: () -> Void
    let startAt: Double
    let progress: ((Double, Double?, Bool) -> Void)?
    let ended: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(videos: videos, selection: $selectedStream, failure: $failure, close: close,
                    startAt: startAt, progress: progress, ended: ended)
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        context.coordinator.configure(controller)
        context.coordinator.loadStream(selectedStream, revision: revision)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        context.coordinator.loadStream(selectedStream, revision: revision)
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.stop()
        controller.delegate = nil
        controller.player = nil
    }

    @MainActor
    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        private let videos: [Playback]
        private let selection: Binding<Int>
        private let failure: Binding<String?>
        private let close: () -> Void
        private let progress: ((Double, Double?, Bool) -> Void)?
        private let ended: (() -> Void)?
        private let player = AVPlayer()
        private weak var controller: AVPlayerViewController?
        private var status: NSKeyValueObservation?
        private var speed: NSKeyValueObservation?
        private var playing: NSKeyValueObservation?
        private var startupTimeout: Task<Void, Never>?
        private var stall: NSObjectProtocol?
        private var completion: NSObjectProtocol?
        private var clock: Any?
        private var openingClock: Any?
        private var skippedOpening = false
        private var captions: PlayerSubtitles?
        private var streamIndex: Int?
        private var revision = 0
        private var failed = false
        private var restoringPosition = false
        private var resume: (time: CMTime, playing: Bool)?
        private var mirrors = StartupMirrors()

        init(videos: [Playback], selection: Binding<Int>, failure: Binding<String?>, close: @escaping () -> Void,
             startAt: Double, progress: ((Double, Double?, Bool) -> Void)?, ended: (() -> Void)?) {
            self.videos = videos
            self.selection = selection
            self.failure = failure
            self.close = close
            self.progress = progress
            self.ended = ended
            if startAt.isFinite, startAt > 0 { resume = (CMTime(seconds: startAt, preferredTimescale: 600), true) }
        }

        func configure(_ controller: AVPlayerViewController) {
            self.controller = controller
            controller.player = player
            controller.delegate = self
            captions = PlayerSubtitles(controller: controller, player: player) { [weak self] in
                self?.updateMenus()
            }
            openingClock = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 600),
                                                         queue: .main) { [weak self] _ in
                Task { @MainActor in self?.updateOpeningAction() }
            }
            if progress != nil {
                clock = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 10, preferredTimescale: 600),
                                                       queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.saveProgress() }
                }
            }
        }

        private func configureSpeeds(canFastForward: Bool) {
            // A stream-specific limit must not overwrite the user's preferred rate.
            speed?.invalidate()
            let rates = PlaybackSpeedPreference.availableRates(canFastForward: canFastForward)
            controller?.speeds = rates.map { rate in
                let label = rate.formatted(.number.precision(.fractionLength(0...2)))
                return AVPlaybackSpeed(rate: rate, localizedName: "\(label)×")
            }
            let preferred = PlaybackSpeedPreference.restore()
            let effective = rates.contains(preferred) ? preferred : 2
            let active = player.rate > 0
            player.defaultRate = effective
            if active, player.rate != effective { player.rate = effective }
            speed = player.observe(\.defaultRate, options: [.new]) { _, change in
                if let rate = change.newValue { PlaybackSpeedPreference.remember(rate) }
            }
        }

        func loadStream(_ index: Int, revision: Int) {
            guard videos.indices.contains(index), streamIndex != index || self.revision != revision else { return }
            if self.revision != revision { mirrors = StartupMirrors() }
            let video = videos[index]
            let position = resume?.time ?? player.currentTime()
            let shouldPlay = resume?.playing ?? (streamIndex == nil || failed || player.timeControlStatus != .paused)
            if position.seconds.isFinite, position.seconds > 0 { resume = (position, shouldPlay) }
            streamIndex = index
            self.revision = revision
            failed = false
            restoringPosition = false

            stopObservingItem()
            player.pause()
            let item = AVPlayerItem(url: video.url)
            item.audioTimePitchAlgorithm = .spectral
            configureSpeeds(canFastForward: false)
            let title = AVMutableMetadataItem()
            title.identifier = .commonIdentifierTitle
            title.value = video.title as NSString
            title.extendedLanguageTag = "und"
            var metadata: [AVMetadataItem] = [title]
            if let summary = video.summary, !summary.isEmpty {
                let description = AVMutableMetadataItem()
                description.identifier = .commonIdentifierDescription
                description.value = summary as NSString
                description.extendedLanguageTag = "und"
                metadata.append(description)
            }
            item.externalMetadata = metadata
            player.replaceCurrentItem(with: item)
            captions?.setTracks(video.subtitles)

            status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                let status = item.status
                Task { @MainActor in self?.updateStatus(status, for: item) }
            }
            playing = player.observe(\.timeControlStatus, options: [.new]) { [weak self, weak item] player, _ in
                guard player.timeControlStatus == .playing else { return }
                Task { @MainActor in
                    guard let self, let item, self.player.currentItem === item,
                          self.streamIndex == self.selection.wrappedValue, !self.failed else { return }
                    self.mirrors.stop()
                    self.startupTimeout?.cancel()
                }
            }
            stall = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] notification in
                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                let reason = error?.localizedDescription ?? "The stream stopped before playback finished."
                Task { @MainActor in self?.reportFailure(reason, for: item) }
            }
            completion = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === item else { return }
                    self.saveProgress(finished: true)
                    self.ended?()
                }
            }
            if shouldPlay, videos.count > 1, mirrors.isAutomatic {
                startupTimeout = Task { [weak self, weak item] in
                    do { try await Task.sleep(for: .seconds(12)) } catch { return }
                    guard let self, let item, self.player.currentItem === item, self.mirrors.isAutomatic,
                          self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate || self.resume?.playing == true else { return }
                    self.reportFailure("The stream took too long to start.", for: item)
                }
            }
            if resume == nil, shouldPlay { player.play() }
        }

        func stop() {
            if let openingClock { player.removeTimeObserver(openingClock) }
            openingClock = nil
            controller?.contextualActions = []
            saveProgress(deferred: true)
            if let clock { player.removeTimeObserver(clock) }
            clock = nil
            speed?.invalidate()
            stopObservingItem()
            captions?.stop()
            player.pause()
            player.replaceCurrentItem(with: nil)
        }

        private func stopObservingItem() {
            status?.invalidate()
            playing?.invalidate()
            startupTimeout?.cancel()
            startupTimeout = nil
            if let stall { NotificationCenter.default.removeObserver(stall) }
            stall = nil
            if let completion { NotificationCenter.default.removeObserver(completion) }
            completion = nil
        }

        private func saveProgress(finished: Bool = false, deferred: Bool = false) {
            guard resume == nil, let item = player.currentItem,
                  item.status == .readyToPlay, let progress else { return }
            let seconds = item.currentTime().seconds
            guard seconds.isFinite, seconds >= 0 else { return }
            let secondsTotal = item.duration.seconds
            let duration = secondsTotal.isFinite && secondsTotal > 0 ? secondsTotal : nil
            if deferred {
                Task { @MainActor in progress(seconds, duration, finished) }
            } else {
                progress(seconds, duration, finished)
            }
        }

        private func updateStatus(_ status: AVPlayerItem.Status, for item: AVPlayerItem) {
            guard player.currentItem === item else { return }
            if status == .readyToPlay, !failed, item.canPlayFastForward {
                configureSpeeds(canFastForward: true)
            }
            if status == .failed {
                reportFailure(item.error?.localizedDescription ?? "The video could not be loaded.", for: item)
            } else if status == .readyToPlay, !failed, !restoringPosition, let resume {
                restoringPosition = true
                player.seek(to: resume.time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.player.currentItem === item, !self.failed else { return }
                        self.resume = nil
                        if resume.playing { self.player.play() }
                    }
                }
            }
        }

        private func reportFailure(_ reason: String, for item: AVPlayerItem) {
            guard player.currentItem === item, let streamIndex, streamIndex == selection.wrappedValue, !failed else { return }
            failed = true
            startupTimeout?.cancel()
            player.pause()
            if let next = mirrors.next(after: streamIndex, count: videos.count) {
                selection.wrappedValue = next
                return
            }
            failure.wrappedValue = reason
        }

        private func updateOpeningAction() {
            guard let controller, let item = player.currentItem else { return }
            let seconds = item.currentTime().seconds
            let visible = !skippedOpening && !restoringPosition && resume == nil && item.status == .readyToPlay
                && seconds >= 0 && seconds < 180 && item.duration.seconds > seconds + 80
            guard visible == controller.contextualActions.isEmpty else { return }
            controller.contextualActions = visible ? [skipAction()] : []
        }

        private func skipAction() -> UIAction {
            UIAction(title: "Skip Opening · 80s", image: UIImage(systemName: "forward.end.fill")) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let item = self.player.currentItem else { return }
                    let target = item.currentTime().seconds + 80
                    guard target.isFinite, target < item.duration.seconds else { return }
                    self.skippedOpening = true
                    self.updateOpeningAction()
                    self.player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                                     toleranceBefore: .zero, toleranceAfter: .zero)
                }
            }
        }

        private func updateMenus() {
            var menus: [UIMenuElement] = []
            menus.append(skipAction())
            if videos.count > 1 {
                let labels = Dictionary(grouping: videos.indices, by: { videos[$0].streamTitle })
                let options = videos.indices.map { index in
                    let name = videos[index].streamTitle
                    let duplicate = (labels[name]?.count ?? 0) > 1
                    let title = duplicate ? "\(name) · Stream \(index + 1)" : name
                    return UIAction(title: title, state: streamIndex == index ? .on : .off) { [weak self] _ in
                        Task { @MainActor in
                            guard let self, self.selection.wrappedValue != index else { return }
                            self.mirrors.stop()
                            self.failure.wrappedValue = nil
                            self.selection.wrappedValue = index
                        }
                    }
                }
                menus.append(UIMenu(title: "Quality", image: UIImage(systemName: "film"),
                                    options: .singleSelection, children: options))
            }
            if let menu = captions?.menu { menus.append(menu) }
            if let menu = captions?.positionMenu { menus.append(menu) }
            if let menu = captions?.translationMenu { menus.append(menu) }
            controller?.transportBarCustomMenuItems = menus
        }

        nonisolated func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
            Task { @MainActor [weak self] in self?.close() }
            return false
        }
    }
}

@MainActor
private func selectEmbeddedSubtitles(in item: AVPlayerItem) async {
    guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible), !Task.isCancelled else { return }
    guard PlaybackCaptionPreference.automatic else {
        if group.allowsEmptySelection { item.select(nil, in: group) }
        return
    }
    let labels = group.options.map { option in
        let language = option.extendedLanguageTag ?? ""
        let forced = option.hasMediaCharacteristic(.containsOnlyForcedSubtitles) ? " forced" : ""
        return "\(option.displayName) \(language)\(forced)"
    }
    if let index = SubtitleLanguagePreference.preferredOrder(for: labels, languages: PlaybackCaptionPreference.languages).first {
        item.select(group.options[index], in: group)
    }
}

enum CaptionEdge: String, CaseIterable {
    case bottom, top, left, right
    var title: String { rawValue.capitalized }
}

@MainActor
private final class CaptionOverlay: UIView {
    private var captions: [SubtitleTimeline.Caption] = []
    var edge = CaptionEdge(rawValue: UserDefaults.standard.string(forKey: "captionEdge") ?? "") ?? .bottom {
        didSet { setNeedsDisplay() }
    }

    func show(_ next: [SubtitleTimeline.Caption]) {
        guard captions != next else { return }
        captions = next
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard !captions.isEmpty, let context = UIGraphicsGetCurrentContext() else { return }
        let sideways = edge == .left || edge == .right
        let width = sideways ? bounds.height : bounds.width
        let height = sideways ? bounds.width : bounds.height
        if sideways {
            context.translateBy(x: bounds.midX, y: bounds.midY)
            context.rotate(by: edge == .left ? .pi / 2 : -.pi / 2)
            context.translateBy(x: -width / 2, y: -height / 2)
        }
        context.setLineJoin(.round)
        // The ASS dialogue style uses a 640 x 360 canvas. The attached Roboto
        // fonts have 2048 units per em and Windows ascent + descent of 2701.
        let scale = bounds.height / 360
        let lineHeight = 26 * scale
        let size = lineHeight * 2048 / 2701
        let margin = sideways ? height * 0.40 : 23 * scale
        let maxWidth = width * 600 / 640
        for top in [false, true] {
            var lines: [(text: NSString, font: UIFont)] = []
            for caption in captions where caption.top == top {
                let name = caption.italic ? "Roboto-MediumItalic" : "Roboto-Medium"
                let font = UIFont(name: name, size: size) ?? UIFont.systemFont(ofSize: size, weight: .medium)
                for paragraph in caption.text.components(separatedBy: "\n") {
                    for line in wrapped(paragraph, font: font, width: maxWidth) {
                        lines.append((line as NSString, font))
                    }
                }
            }
            let atTop = edge == .top ? !top : top
            let origin = atTop ? margin : max(margin, height - margin - CGFloat(lines.count) * lineHeight)
            for (index, line) in lines.enumerated() {
                let baseline = origin + CGFloat(index) * lineHeight + lineHeight * 2146 / 2701
                let x = (width - line.text.size(withAttributes: [.font: line.font]).width) / 2
                let point = CGPoint(x: x, y: baseline - line.font.ascender)
                // Paint the outline first so the fill keeps the original stem weight.
                line.text.draw(at: point, withAttributes: [
                    .font: line.font, .strokeColor: UIColor.black, .strokeWidth: 100 * 2 * 1.3 * scale / size
                ])
                line.text.draw(at: point, withAttributes: [.font: line.font, .foregroundColor: UIColor.white])
            }
        }
    }

    private func wrapped(_ text: String, font: UIFont, width: CGFloat) -> [String] {
        func measure(_ value: String) -> CGFloat {
            (value as NSString).size(withAttributes: [.font: font]).width
        }
        let words = text.split(whereSeparator: \.isWhitespace)
        var lines: [String] = []
        var line = ""
        for word in words {
            let candidate = line.isEmpty ? String(word) : line + " " + word
            if measure(candidate) <= width {
                line = candidate
                continue
            }
            if !line.isEmpty { lines.append(line) }
            line = ""
            for character in word {
                if !line.isEmpty, measure(line + String(character)) > width {
                    lines.append(line)
                    line = ""
                }
                line.append(character)
            }
        }
        if !line.isEmpty { lines.append(line) }
        // ASS WrapStyle 0 balances adjacent lines, preferring a longer first line.
        for index in lines.indices.dropLast().reversed() {
            while let space = lines[index].lastIndex(of: " ") {
                let upper = String(lines[index][..<space])
                let lower = String(lines[index][lines[index].index(after: space)...]) + " " + lines[index + 1]
                guard measure(lower) <= width, measure(upper) >= measure(lower) else { break }
                lines[index] = upper
                lines[index + 1] = lower
            }
        }
        return lines
    }
}

@MainActor
private final class PlayerSubtitles {
    private weak var controller: AVPlayerViewController?
    private let player: AVPlayer
    private let menuChanged: () -> Void
    private var tracks: [PlaybackSubtitleTrack] = []
    private let caption = CaptionOverlay()
    private var clock: Any?
    private var task: Task<Void, Never>?
    private var selected: Int?
    private var timeline: SubtitleTimeline?
    private var preference: Preference = PlaybackCaptionPreference.automatic
        ? (SubtitleTranslationPreference.automatic ? .danish : .automatic) : .off
    private var translationPreset = SubtitleTranslationPreference.preset
    private var translationBuffer: SubtitleTranslationBuffer?
    private var translationTask: Task<Void, Never>?
    private var retryTranslationAfter = Date.distantPast
    private var translationUnavailable = false

    private enum Preference {
        case automatic
        case off
        case track(String)
        case danish
    }

    private var englishTrackIndex: Int? {
        tracks.firstIndex { SubtitleLanguagePreference.isEnglish($0.title) }
    }

    private var isDanish: Bool {
        guard case .danish = preference, let selected, tracks.indices.contains(selected) else { return false }
        return SubtitleLanguagePreference.isEnglish(tracks[selected].title)
    }

    init(controller: AVPlayerViewController, player: AVPlayer, menuChanged: @escaping () -> Void) {
        self.controller = controller
        self.player = player
        self.menuChanged = menuChanged
        controller.loadViewIfNeeded()
        if let overlay = controller.contentOverlayView {
            configureCaption(in: overlay)
        }
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateCaption() }
        }
    }

    func setTracks(_ tracks: [PlaybackSubtitleTrack]) {
        self.tracks = tracks
        controller?.allowedSubtitleOptionLanguages = tracks.isEmpty ? nil : []
        var order = SubtitleLanguagePreference.preferredOrder(for: tracks.map(\.title),
                                                              languages: PlaybackCaptionPreference.languages)
        switch preference {
        case .automatic:
            break
        case .off:
            order = []
        case .danish:
            if let index = englishTrackIndex {
                order.removeAll { $0 == index }
                order.insert(index, at: 0)
            }
        case .track(let title):
            if let index = tracks.firstIndex(where: { $0.title == title }) {
                order.removeAll { $0 == index }
                order.insert(index, at: 0)
            }
        }
        load(order, automatically: true)
        if tracks.isEmpty, let item = player.currentItem {
            task = Task { await selectEmbeddedSubtitles(in: item) }
        }
    }

    func stop() {
        task?.cancel()
        clearTranslation()
        if let clock { player.removeTimeObserver(clock) }
        clock = nil
        caption.removeFromSuperview()
    }

    private func configureCaption(in overlay: UIView) {
        caption.isOpaque = false
        caption.backgroundColor = .clear
        caption.contentMode = .redraw
        caption.isUserInteractionEnabled = false
        caption.frame = overlay.bounds
        caption.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.addSubview(caption)
    }

    var positionMenu: UIMenu? {
        guard !tracks.isEmpty else { return nil }
        let choices = CaptionEdge.allCases.map { edge in
            UIAction(title: edge.title, state: edge == caption.edge ? .on : .off) { [weak self] _ in
                Task { @MainActor in
                    self?.caption.edge = edge
                    UserDefaults.standard.set(edge.rawValue, forKey: "captionEdge")
                    self?.menuChanged()
                }
            }
        }
        return UIMenu(title: "Subtitle Position", image: UIImage(systemName: "rectangle.inset.filled"),
                      options: .singleSelection, children: choices)
    }

    var menu: UIMenu? {
        guard !tracks.isEmpty else { return nil }
        let off = UIAction(title: "Off", state: selected == nil ? .on : .off) { [weak self] _ in
            Task { @MainActor in self?.select(nil) }
        }
        let options = tracks.enumerated().map { index, track in
            UIAction(title: track.title, state: selected == index && !isDanish ? .on : .off) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let currentIndex = self.tracks.firstIndex(of: track) else { return }
                    self.select(currentIndex)
                }
            }
        }
        let automatic = UIAction(title: "Auto") { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.preference = SubtitleTranslationPreference.automatic ? .danish : .automatic
                self.setTracks(self.tracks)
            }
        }
        var choices = [off, automatic] + options
        if englishTrackIndex != nil {
            choices.append(UIAction(title: "Danish (translated)", state: isDanish ? .on : .off) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let index = self.englishTrackIndex else { return }
                    self.preference = .danish
                    self.load([index], automatically: false)
                }
            })
        }
        return UIMenu(title: "Mizuyomi Subtitles", image: UIImage(systemName: "captions.bubble"),
                      options: .singleSelection, children: choices)
    }

    var translationMenu: UIMenu? {
        guard isDanish else { return nil }
        let presets = SubtitleTranslationPreset.allCases.map { preset in
            UIAction(title: preset.title, state: preset == translationPreset ? .on : .off) { [weak self] _ in
                Task { @MainActor in self?.setTranslationPreset(preset) }
            }
        }
        let status = translationUnavailable ? "Translator unavailable · English fallback" : translationPreset.title
        return UIMenu(title: "Translation Quality", subtitle: status, image: UIImage(systemName: "character.bubble"),
                      options: .singleSelection, children: presets)
    }

    private func select(_ index: Int?) {
        if let index {
            guard tracks.indices.contains(index) else { return }
            preference = .track(tracks[index].title)
        } else {
            preference = .off
        }
        load(index.map { [$0] } ?? [], automatically: false)
    }

    private func load(_ candidates: [Int], automatically: Bool) {
        task?.cancel()
        clearTranslation()
        selected = candidates.first
        timeline = nil
        updateCaption()
        menuChanged()
        guard !candidates.isEmpty else {
            if let item = player.currentItem, !tracks.isEmpty {
                task = Task {
                    if let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                       group.allowsEmptySelection, !Task.isCancelled { item.select(nil, in: group) }
                }
            }
            return
        }
        task = Task { [weak self] in
            guard let self else { return }
            for index in candidates {
                do {
                    let track = tracks[index]
                    var request = URLRequest(url: track.url, timeoutInterval: 15)
                    track.requestHeaders.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
                    let (data, response) = try await URLSession.shared.data(for: request)
                    guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                        throw SubtitleError.downloadFailed
                    }
                    let cues = try SubtitleTimeline(data: data)
                    guard !Task.isCancelled else { return }
                    if let item = player.currentItem,
                       let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                       group.allowsEmptySelection, !Task.isCancelled {
                        item.select(nil, in: group)
                    }
                    guard !Task.isCancelled else { return }
                    selected = index
                    timeline = cues
                    if isDanish { translationBuffer = SubtitleTranslationBuffer(timeline: cues) }
                    updateCaption()
                    menuChanged()
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    if !automatically {
                        let message = UIAlertController(title: "Subtitles Unavailable",
                                                        message: error.localizedDescription, preferredStyle: .alert)
                        message.addAction(UIAlertAction(title: "OK", style: .default))
                        controller?.present(message, animated: true)
                    }
                }
            }
            selected = nil
            controller?.allowedSubtitleOptionLanguages = nil
            menuChanged()
            if automatically, let item = player.currentItem {
                await selectEmbeddedSubtitles(in: item)
            }
        }
    }

    private func updateCaption() {
        guard clock != nil else { return }
        if caption.superview == nil, let overlay = controller?.contentOverlayView {
            configureCaption(in: overlay)
        }
        let seconds = player.currentTime().seconds
        let visible = timeline?.captions(at: seconds, translations: translationBuffer?.translations ?? [:],
                                  showOriginal: translationBuffer == nil || translationUnavailable
                                    || SubtitleTranslationPreference.englishFallback)
        caption.show(visible ?? [])
        translateAhead(at: seconds)
    }

    private func setTranslationPreset(_ preset: SubtitleTranslationPreset) {
        guard isDanish, translationPreset != preset else { return }
        translationPreset = preset
        clearTranslation()
        if let timeline { translationBuffer = SubtitleTranslationBuffer(timeline: timeline) }
        updateCaption()
        menuChanged()
    }

    private func clearTranslation() {
        translationTask?.cancel()
        translationTask = nil
        translationBuffer = nil
        retryTranslationAfter = .distantPast
        translationUnavailable = false
    }

    private func translateAhead(at seconds: Double) {
        guard translationTask == nil, Date.now >= retryTranslationAfter,
              let batch = translationBuffer?.next(at: seconds) else { return }
        guard let service = SubtitleTranslationService(address: SubtitleTranslationPreference.url) else {
            translationFailed()
            return
        }
        let preset = translationPreset
        translationTask = Task { [weak self] in
            do {
                let result = try await service.translate(batch, preset: preset)
                guard !Task.isCancelled, let self else { return }
                translationTask = nil
                translationBuffer?.accept(result, for: batch)
                if translationUnavailable {
                    translationUnavailable = false
                    menuChanged()
                }
                updateCaption()
            } catch {
                guard !Task.isCancelled, let self else { return }
                translationTask = nil
                if let failure = error as? SubtitleTranslationService.Failure, case .busy = failure {
                    retryTranslationAfter = .now.addingTimeInterval(1.5)
                } else {
                    translationFailed()
                }
            }
        }
    }

    private func translationFailed() {
        retryTranslationAfter = .now.addingTimeInterval(10)
        guard !translationUnavailable else { return }
        translationUnavailable = true
        menuChanged()
        updateCaption()
    }
}
