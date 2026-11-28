import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct PlaybackView: View {
    let video: Playback
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    var body: some View {
        ZStack {
            NativePlayer(video: video, failure: $failure, close: { dismiss() })
                .ignoresSafeArea()

            if let failure {
                VStack(spacing: 28) {
                    Text("Playback unavailable").font(.title)
                    Text(failure).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Close") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .focused($failureFocused)
                }
                .padding(56)
                .frame(maxWidth: 1000)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
                .focusSection()
                .onAppear { failureFocused = true }
                .onExitCommand { dismiss() }
            }
        }
        .background(.black)
    }

    @FocusState private var failureFocused: Bool
}

private struct NativePlayer: UIViewControllerRepresentable {
    let video: Playback
    @Binding var failure: String?
    let close: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(close: close) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let item = AVPlayerItem(url: video.url)
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = video.title as NSString
        item.externalMetadata = [title]

        let controller = AVPlayerViewController()
        let player = AVPlayer(playerItem: item)
        controller.player = player
        controller.delegate = context.coordinator
        controller.speeds = [
            AVPlaybackSpeed(rate: 1, localizedName: "Normal speed"),
            AVPlaybackSpeed(rate: 1.25, localizedName: "One and a quarter times speed"),
            AVPlaybackSpeed(rate: 1.5, localizedName: "One and a half times speed"),
            AVPlaybackSpeed(rate: 1.75, localizedName: "One and three quarters times speed"),
            AVPlaybackSpeed(rate: 2, localizedName: "Double speed")
        ]
        if !video.subtitles.isEmpty {
            context.coordinator.captions = PlayerSubtitles(controller: controller, player: player, tracks: video.subtitles)
        }

        let failure = $failure
        context.coordinator.status = item.observe(\.status, options: [.initial, .new]) { item, _ in
            guard item.status == .failed else { return }
            let reason = item.error?.localizedDescription ?? "The video could not be loaded."
            Task { @MainActor in failure.wrappedValue = reason }
        }
        context.coordinator.stall = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { notification in
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let reason = error?.localizedDescription ?? "The stream stopped before playback finished."
            Task { @MainActor in failure.wrappedValue = reason }
        }
        player.play()
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.captions?.stop()
        coordinator.status?.invalidate()
        if let stall = coordinator.stall { NotificationCenter.default.removeObserver(stall) }
        controller.player?.pause()
        controller.player = nil
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        let close: () -> Void
        var status: NSKeyValueObservation?
        var stall: NSObjectProtocol?
        var captions: PlayerSubtitles?

        init(close: @escaping () -> Void) {
            self.close = close
        }

        func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
            close()
            return false
        }
    }
}

@MainActor
private final class PlayerSubtitles {
    private weak var controller: AVPlayerViewController?
    private let player: AVPlayer
    private let tracks: [PlaybackSubtitleTrack]
    private let caption = UILabel()
    private let background = UIView()
    private var clock: Any?
    private var task: Task<Void, Never>?
    private var selected: Int?
    private var timeline: SubtitleTimeline?

    init(controller: AVPlayerViewController, player: AVPlayer, tracks: [PlaybackSubtitleTrack]) {
        self.controller = controller
        self.player = player
        self.tracks = tracks
        controller.loadViewIfNeeded()
        if let overlay = controller.contentOverlayView {
            configureCaption(in: overlay)
        }
        updateMenu()
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateCaption() }
        }
    }

    func stop() {
        task?.cancel()
        if let clock { player.removeTimeObserver(clock) }
        clock = nil
        background.removeFromSuperview()
    }

    private func configureCaption(in overlay: UIView) {
        background.translatesAutoresizingMaskIntoConstraints = false
        background.backgroundColor = UIColor.black.withAlphaComponent(0.82)
        background.layer.cornerRadius = 12
        background.isUserInteractionEnabled = false
        background.isHidden = true
        caption.translatesAutoresizingMaskIntoConstraints = false
        caption.textAlignment = .center
        caption.textColor = .white
        caption.font = .preferredFont(forTextStyle: .title2)
        caption.adjustsFontForContentSizeCategory = true
        caption.numberOfLines = 0
        overlay.addSubview(background)
        background.addSubview(caption)
        NSLayoutConstraint.activate([
            background.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            background.bottomAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.bottomAnchor, constant: -38),
            background.widthAnchor.constraint(lessThanOrEqualTo: overlay.widthAnchor, multiplier: 0.82),
            caption.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20),
            caption.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -20),
            caption.topAnchor.constraint(equalTo: background.topAnchor, constant: 9),
            caption.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -9)
        ])
    }

    private func updateMenu() {
        let off = UIAction(title: "Off", state: selected == nil ? .on : .off) { [weak self] _ in
            Task { @MainActor in self?.select(nil) }
        }
        let options = tracks.enumerated().map { index, track in
            UIAction(title: track.title, state: selected == index ? .on : .off) { [weak self] _ in
                Task { @MainActor in self?.select(index) }
            }
        }
        controller?.transportBarCustomMenuItems = [UIMenu(title: "Source Subtitles", image: UIImage(systemName: "captions.bubble"),
                                                         options: .singleSelection, children: [off] + options)]
    }

    private func select(_ index: Int?) {
        task?.cancel()
        selected = index
        timeline = nil
        updateCaption()
        updateMenu()
        guard let index else { return }
        let url = tracks[index].url
        task = Task { [weak self] in
            do {
                let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15))
                guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                    throw SubtitleError.downloadFailed
                }
                let cues = try SubtitleTimeline(data: data)
                guard !Task.isCancelled, let self else { return }
                if let item = player.currentItem,
                   let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                   group.allowsEmptySelection, !Task.isCancelled {
                    item.select(nil, in: group)
                }
                guard !Task.isCancelled else { return }
                timeline = cues
                updateCaption()
            } catch {
                guard !Task.isCancelled, let self else { return }
                selected = nil
                updateMenu()
                let message = UIAlertController(title: "Subtitles Unavailable", message: error.localizedDescription, preferredStyle: .alert)
                message.addAction(UIAlertAction(title: "OK", style: .default))
                controller?.present(message, animated: true)
            }
        }
    }

    private func updateCaption() {
        guard clock != nil else { return }
        if background.superview == nil, let overlay = controller?.contentOverlayView {
            configureCaption(in: overlay)
        }
        let text = timeline?.text(at: player.currentTime().seconds)
        if caption.text != text { caption.text = text }
        background.isHidden = text == nil
    }
}
