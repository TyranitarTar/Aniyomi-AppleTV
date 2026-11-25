import AVFoundation
import AVKit
import SwiftUI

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
        coordinator.status?.invalidate()
        if let stall = coordinator.stall { NotificationCenter.default.removeObserver(stall) }
        controller.player?.pause()
        controller.player = nil
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        let close: () -> Void
        var status: NSKeyValueObservation?
        var stall: NSObjectProtocol?

        init(close: @escaping () -> Void) {
            self.close = close
        }

        func playerViewControllerShouldDismiss(_ playerViewController: AVPlayerViewController) -> Bool {
            close()
            return false
        }
    }
}
