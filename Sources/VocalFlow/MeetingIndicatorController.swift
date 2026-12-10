import AppKit
import Combine
import SwiftUI

/// Floating "recording" pill on the right edge of the screen while a meeting is
/// being transcribed — visible over full-screen calls, so it's always clear that
/// VocalFlow is listening. Settings → Preferences → Live meeting indicator.
@MainActor
final class MeetingIndicatorController {
    private let appState: AppState
    private let recorder: MeetingRecorder
    private let onOpenNote: () -> Void
    private var panel: NSPanel?
    private var cancellables = Set<AnyCancellable>()

    init(appState: AppState, recorder: MeetingRecorder, onOpenNote: @escaping () -> Void) {
        self.appState = appState
        self.recorder = recorder
        self.onOpenNote = onOpenNote
        recorder.$state
            .combineLatest(appState.$liveMeetingIndicator)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state, enabled in
                if enabled && state != .idle { self?.show() } else { self?.hide() }
            }
            .store(in: &cancellables)
    }

    private func show() {
        if panel == nil { buildPanel() }
        guard let panel, let screen = NSScreen.main?.visibleFrame else { return }
        let size = panel.contentView?.fittingSize ?? NSSize(width: 64, height: 150)
        panel.setContentSize(size)
        panel.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 10, y: screen.midY - size.height / 2))
        panel.orderFrontRegardless()
    }

    private func hide() {
        panel?.orderOut(nil)
    }

    private func buildPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 64, height: 150),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: MeetingIndicatorView(recorder: recorder, onOpenNote: onOpenNote))
        self.panel = panel
    }
}

private struct MeetingIndicatorView: View {
    @ObservedObject var recorder: MeetingRecorder
    let onOpenNote: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Button(action: onOpenNote) {
                VStack(spacing: 6) {
                    if recorder.state == .stopping {
                        ProgressView().controlSize(.small)
                    } else {
                        PulsingDot()
                    }
                    ElapsedText(since: recorder.recordingStartedAt)
                }
            }
            .buttonStyle(.plain)
            .help("Open the meeting note")

            if recorder.state == .recording {
                Button {
                    Task { await recorder.stop() }
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.vlTextPrimary)
                        .frame(width: 30, height: 30)
                        .background(Color.vlControlBg, in: Circle())
                        .overlay(Circle().stroke(Color.vlControlBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Stop recording")
            }
        }
        .padding(.vertical, 12)
        .frame(width: 64)
        .background(Color.vlWindowBg.opacity(0.94), in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.vlError.opacity(0.5), lineWidth: 1))
        .preferredColorScheme(.dark)
    }
}
