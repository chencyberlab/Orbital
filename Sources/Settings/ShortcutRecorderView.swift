import AppKit
import Carbon
import SwiftUI

@MainActor
private final class ShortcutRecorderState: ObservableObject {
    @Published var isRecording = false
    @Published var recorderHint: String?
}

/// Interactive macOS global shortcut recorder that suspends the active HotkeyManager
/// while capturing so pressing the existing shortcut never toggles the launcher.
public struct ShortcutRecorderView: View {
    @ObservedObject var model: OrbitalAppModel
    @StateObject private var viewState = ShortcutRecorderState()

    public init(model: OrbitalAppModel) {
        self.model = model
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ShortcutCaptureRepresentable(
                    hotkey: model.configuration.hotkey,
                    isRecording: $viewState.isRecording,
                    onStartRecording: {
                        viewState.recorderHint = "Press your desired modifier + key combination (Esc to cancel)…"
                        model.suspendHotkeyForRecording()
                    },
                    onCancelRecording: {
                        viewState.recorderHint = nil
                        model.resumeHotkeyAfterRecording()
                    },
                    onCaptured: { captured in
                        viewState.recorderHint = nil
                        // Resume first so HotkeyManager accepts live registration immediately
                        model.resumeHotkeyAfterRecording()
                        if model.updateHotkey(captured) && captured.mayBlockOptionCharacters {
                            viewState.recorderHint = "Note: ⌥ shortcuts without ⌘ or ⌃ can stop you typing special characters (such as ø or ©) in other apps."
                        }
                    },
                    onInvalidKey: { message in
                        viewState.recorderHint = message
                    }
                )
                .frame(width: 210, height: 32)

                Button("Restore Default (⌃⌥Space)") {
                    if viewState.isRecording {
                        viewState.isRecording = false
                        model.resumeHotkeyAfterRecording()
                    }
                    viewState.recorderHint = nil
                    model.restoreDefaultHotkey()
                }
                .disabled(model.configuration.hotkey == .defaultHotkey && model.hotkeyStatus.isActive)
            }

            if let hint = viewState.recorderHint {
                Label(hint, systemImage: "keyboard")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            statusBadge

            if let error = model.lastErrorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let ok = model.statusMessage {
                Label(ok, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
            }
        }
        .onDisappear {
            if viewState.isRecording {
                viewState.isRecording = false
                model.resumeHotkeyAfterRecording()
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch model.hotkeyStatus {
        case .registered(let hk):
            Label("Registered globally: \(hk.displayString)", systemImage: "checkmark.seal.fill")
                .font(.callout)
                .foregroundStyle(.green)
        case .suspendedForRecording:
            Label("Global shortcut paused while recording", systemImage: "pause.circle.fill")
                .font(.callout)
                .foregroundStyle(.blue)
        case .failed(_, let message):
            VStack(alignment: .leading, spacing: 4) {
                Label("Registration unavailable: \(message)", systemImage: "exclamationmark.octagon.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                Text("You can still open Orbital at any time from the menu bar icon.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .unregistered:
            Label("Global shortcut not registered. Open Orbital from the menu bar or record a shortcut above.", systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ShortcutCaptureRepresentable: NSViewRepresentable {
    let hotkey: HotkeyConfiguration
    @Binding var isRecording: Bool
    let onStartRecording: () -> Void
    let onCancelRecording: () -> Void
    let onCaptured: (HotkeyConfiguration) -> Void
    let onInvalidKey: (String) -> Void

    func makeNSView(context: Context) -> ShortcutCaptureButton {
        let view = ShortcutCaptureButton()
        view.onStartRecording = {
            isRecording = true
            onStartRecording()
        }
        view.onCancelRecording = {
            isRecording = false
            onCancelRecording()
        }
        view.onCaptured = { captured in
            isRecording = false
            onCaptured(captured)
        }
        view.onInvalidKey = onInvalidKey
        return view
    }

    func updateNSView(_ nsView: ShortcutCaptureButton, context: Context) {
        nsView.displayedHotkey = hotkey
        nsView.setRecordingState(isRecording)
    }
}

@MainActor
private final class ShortcutCaptureButton: NSButton {
    var displayedHotkey: HotkeyConfiguration = .defaultHotkey {
        didSet { updateLabel() }
    }
    var onStartRecording: (() -> Void)?
    var onCancelRecording: (() -> Void)?
    var onCaptured: ((HotkeyConfiguration) -> Void)?
    var onInvalidKey: ((String) -> Void)?

    private var recording = false
    private var localKeyMonitor: Any?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .rounded
        font = NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)
        target = self
        action = #selector(toggleRecording)
        setAccessibilityLabel("Global shortcut recorder")
        updateLabel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
        }
    }

    func setRecordingState(_ newValue: Bool) {
        guard recording != newValue else { return }
        recording = newValue
        if !recording {
            removeMonitor()
        }
        updateLabel()
    }

    @objc private func toggleRecording() {
        if recording {
            cancelRecording()
        } else {
            beginRecording()
        }
    }

    private func beginRecording() {
        recording = true
        updateLabel()
        onStartRecording?()

        removeMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.recording else { return event }
            return self.handleCapturedKeyEvent(event)
        }
    }

    private func cancelRecording() {
        recording = false
        removeMonitor()
        updateLabel()
        onCancelRecording?()
    }

    private func handleCapturedKeyEvent(_ event: NSEvent) -> NSEvent? {
        // Escape without modifiers cancels recording
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == UInt16(kVK_Escape) && flags.isEmpty {
            cancelRecording()
            return nil
        }

        let keyCode = UInt32(event.keyCode)
        if HotkeyConfiguration.modifierOnlyKeyCodes.contains(keyCode) {
            return nil
        }

        var modifiers: [HotkeyModifier] = []
        if flags.contains(.control) { modifiers.append(.control) }
        if flags.contains(.option) { modifiers.append(.option) }
        if flags.contains(.shift) { modifiers.append(.shift) }
        if flags.contains(.command) { modifiers.append(.command) }

        guard !modifiers.isEmpty else {
            onInvalidKey?("Include at least one modifier key (⌃, ⌥, ⇧, or ⌘).")
            return nil
        }

        let candidate = HotkeyConfiguration(keyCode: keyCode, modifiers: modifiers)
        if let reason = candidate.validationFailureReason {
            onInvalidKey?("\(reason).")
            return nil
        }

        recording = false
        removeMonitor()
        displayedHotkey = candidate
        onCaptured?(candidate)
        return nil
    }

    private func removeMonitor() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private func updateLabel() {
        if recording {
            title = "Type Shortcut… (Esc)"
        } else {
            title = displayedHotkey.displayString
        }
    }
}
