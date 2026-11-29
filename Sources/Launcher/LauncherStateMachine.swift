import Foundation

public enum LauncherPresentationState: Equatable, Sendable {
    case hidden
    case opening
    case visible
    case transitioning
    case closing
}

public enum FolderTransitionDirection: Equatable, Sendable {
    case forward
    case backward
}

public enum LauncherToggleAction: Equatable, Sendable {
    case open
    case close
}

/// Explicit presentation state machine with monotonically increasing transition tokens
/// so rapid hotkey toggles and folder navigations cancel stale completion handlers cleanly.
public struct LauncherStateMachine: Equatable, Sendable {
    public private(set) var state: LauncherPresentationState = .hidden
    public private(set) var transitionToken: UInt64 = 0

    public init() {}

    public var isVisibleOrAnimating: Bool {
        state != .hidden
    }

    /// Users can interact as soon as entrance starts (do not block selection until entrance ends),
    /// but duplicate activations are blocked during folder transitions and exit.
    public var allowsItemActivation: Bool {
        state == .opening || state == .visible
    }

    public func toggleAction() -> LauncherToggleAction {
        switch state {
        case .hidden, .closing:
            return .open
        case .opening, .visible, .transitioning:
            return .close
        }
    }

    /// Starts (or reverses from `.closing`) an entrance animation. Always increments `transitionToken`.
    @discardableResult
    public mutating func beginOpen() -> UInt64 {
        transitionToken &+= 1
        state = .opening
        return transitionToken
    }

    /// Completes entrance only if `token` still matches the active transition.
    @discardableResult
    public mutating func completeOpen(token: UInt64) -> Bool {
        guard token == transitionToken, state == .opening else {
            return false
        }
        state = .visible
        return true
    }

    /// Starts an exit animation from any active state. Returns `nil` if already `.hidden` or `.closing`.
    @discardableResult
    public mutating func beginClose() -> UInt64? {
        switch state {
        case .hidden, .closing:
            return nil
        case .opening, .visible, .transitioning:
            transitionToken &+= 1
            state = .closing
            return transitionToken
        }
    }

    /// Completes exit only if `token` still matches (prevents stale completion handlers from hiding a reopened launcher).
    @discardableResult
    public mutating func completeClose(token: UInt64) -> Bool {
        guard token == transitionToken, state == .closing else {
            return false
        }
        state = .hidden
        return true
    }

    /// Starts a folder page transition. Allowed from `.opening`, `.visible`, or replacing an active `.transitioning`.
    @discardableResult
    public mutating func beginFolderTransition() -> UInt64? {
        switch state {
        case .opening, .visible, .transitioning:
            transitionToken &+= 1
            state = .transitioning
            return transitionToken
        case .hidden, .closing:
            return nil
        }
    }

    /// Completes a folder transition only if `token` still matches.
    @discardableResult
    public mutating func completeFolderTransition(token: UInt64) -> Bool {
        guard token == transitionToken, state == .transitioning else {
            return false
        }
        state = .visible
        return true
    }

    /// Immediate force-reset (used on teardown or display disconnect recovery).
    public mutating func forceHide() {
        transitionToken &+= 1
        state = .hidden
    }
}
