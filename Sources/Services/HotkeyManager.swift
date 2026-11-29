import Carbon
import Foundation

public enum HotkeyRegistrationStatus: Equatable, Sendable {
    case registered(HotkeyConfiguration)
    case suspendedForRecording
    case failed(hotkey: HotkeyConfiguration, message: String)
    case unregistered

    public var isActive: Bool {
        if case .registered = self { return true }
        return false
    }

    public var statusDescription: String {
        switch self {
        case .registered(let hk):
            return "Active (\(hk.displayString))"
        case .suspendedForRecording:
            return "Paused while recording shortcut…"
        case .failed(_, let message):
            return message
        case .unregistered:
            return "Not registered"
        }
    }
}

/// Manages the single global Orbital hotkey using Carbon's narrowly scoped `RegisterEventHotKey` API.
/// Does not require Accessibility or Input Monitoring permissions and cleanly rolls back failed changes.
@MainActor
public final class HotkeyManager {
    private static let signature: OSType = 0x4F524254 // 'ORBT'
    private static let hotKeyIDValue: UInt32 = 1

    public var onHotKeyPressed: (() -> Void)?
    public var onStatusChanged: ((HotkeyRegistrationStatus) -> Void)?

    public private(set) var currentHotkey: HotkeyConfiguration?
    public private(set) var status: HotkeyRegistrationStatus = .unregistered {
        didSet {
            if status != oldValue {
                onStatusChanged?(status)
            }
        }
    }

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var suspendedHotkey: HotkeyConfiguration?
    private var isSuspended = false
    private var lastTriggerUptime: TimeInterval = 0
    private let minimumTriggerInterval: TimeInterval = 0.06 // guards against hardware key-bounce while permitting rapid toggles

    public init() {}

    deinit {
        // Explicit unregister() should always be called before teardown.
    }

    /// Registers a new hotkey. If registration fails, retains/restores the previous working hotkey.
    @discardableResult
    public func register(_ hotkey: HotkeyConfiguration) -> Result<HotkeyConfiguration, HotkeyRegistrationError> {
        guard hotkey.isValid else {
            let err = HotkeyRegistrationError.invalidCombination("Shortcut must include at least one modifier key and a non-modifier key.")
            return .failure(err)
        }

        if isSuspended {
            suspendedHotkey = hotkey
            currentHotkey = hotkey
            return .success(hotkey)
        }

        do {
            try ensureEventHandlerInstalled()
        } catch {
            let msg = "Failed to install system hotkey event handler."
            status = .failed(hotkey: hotkey, message: msg)
            return .failure(.osRegistrationFailed(status: -1, message: msg))
        }

        let previousHotkey = currentHotkey
        unregisterCurrentHotKeyRef()

        let registerStatus = registerCarbonHotKey(hotkey)
        if registerStatus == noErr {
            currentHotkey = hotkey
            status = .registered(hotkey)
            return .success(hotkey)
        }

        // Registration failed: attempt to restore the previously working hotkey so the user is never left broken.
        let errorMessage = Self.describeOSStatus(registerStatus, for: hotkey)
        if let previousHotkey, registerCarbonHotKey(previousHotkey) == noErr {
            currentHotkey = previousHotkey
            status = .registered(previousHotkey)
            return .failure(.osRegistrationFailed(status: registerStatus, message: "\(errorMessage) Previous shortcut (\(previousHotkey.displayString)) was restored."))
        }

        currentHotkey = nil
        status = .failed(hotkey: hotkey, message: errorMessage)
        return .failure(.osRegistrationFailed(status: registerStatus, message: errorMessage))
    }

    /// Temporarily suspends the active global hotkey while the Settings shortcut recorder is capturing input.
    public func suspendForRecording() {
        guard !isSuspended else { return }
        isSuspended = true
        suspendedHotkey = currentHotkey
        unregisterCurrentHotKeyRef()
        status = .suspendedForRecording
    }

    /// Resumes the global hotkey after shortcut recording completes or cancels.
    public func resumeAfterRecording() {
        guard isSuspended else { return }
        isSuspended = false
        let toRestore = suspendedHotkey ?? currentHotkey
        suspendedHotkey = nil
        if let toRestore {
            _ = register(toRestore)
        } else {
            status = .unregistered
        }
    }

    /// Unregisters all hotkeys and removes the Carbon event handler cleanly (must be called on Quit).
    public func unregisterAll() {
        isSuspended = false
        suspendedHotkey = nil
        unregisterCurrentHotKeyRef()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        currentHotkey = nil
        status = .unregistered
    }

    // MARK: - Internal Carbon Bridge

    private func ensureEventHandlerInstalled() throws {
        guard eventHandlerRef == nil else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handlerRef: EventHandlerRef?
        let osStatus = InstallEventHandler(
            GetEventDispatcherTarget(),
            Self.carbonHotKeyCallback,
            1,
            &eventSpec,
            userData,
            &handlerRef
        )
        guard osStatus == noErr, let installed = handlerRef else {
            throw HotkeyRegistrationError.osRegistrationFailed(
                status: osStatus,
                message: "Could not install keyboard event handler (OSStatus \(osStatus))."
            )
        }
        self.eventHandlerRef = installed
    }

    private func registerCarbonHotKey(_ hotkey: HotkeyConfiguration) -> OSStatus {
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: Self.hotKeyIDValue)
        var newRef: EventHotKeyRef?
        let osStatus = RegisterEventHotKey(
            hotkey.keyCode,
            hotkey.carbonModifiers,
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &newRef
        )
        if osStatus == noErr, let newRef {
            self.hotKeyRef = newRef
            return noErr
        }
        return osStatus == noErr ? OSStatus(eventInternalErr) : osStatus
    }

    private func unregisterCurrentHotKeyRef() {
        if let existing = hotKeyRef {
            UnregisterEventHotKey(existing)
            hotKeyRef = nil
        }
    }

    private func handleCarbonHotKeyEvent() {
        guard !isSuspended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastTriggerUptime < minimumTriggerInterval {
            return
        }
        lastTriggerUptime = now
        onHotKeyPressed?()
    }

    private static let carbonHotKeyCallback: EventHandlerUPP = { _, event, userData in
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }

        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )
        guard status == noErr,
              hotKeyID.signature == HotkeyManager.signature,
              hotKeyID.id == HotkeyManager.hotKeyIDValue else {
            return OSStatus(eventNotHandledErr)
        }

        let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
        MainActor.assumeIsolated {
            manager.handleCarbonHotKeyEvent()
        }
        return noErr
    }

    private static func describeOSStatus(_ status: OSStatus, for hotkey: HotkeyConfiguration) -> String {
        if status == OSStatus(eventHotKeyExistsErr) {
            return "Shortcut \(hotkey.displayString) is already reserved by macOS or another application."
        }
        return "Could not register shortcut \(hotkey.displayString) (system error \(status)). You can still open Orbital from the menu bar."
    }
}

public enum HotkeyRegistrationError: Error, LocalizedError, Equatable, Sendable {
    case invalidCombination(String)
    case osRegistrationFailed(status: OSStatus, message: String)

    public var errorDescription: String? {
        switch self {
        case .invalidCombination(let msg), .osRegistrationFailed(_, let msg):
            return msg
        }
    }
}
