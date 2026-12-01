import Foundation

/// The app expected to come forward after the launcher opens an item while staying on screen
/// (the app itself for an application item, or the default handler of a website or file).
public struct LaunchHandoffTarget: Equatable, Sendable {
    public var bundleIdentifier: String?
    /// Standardized path of the app bundle.
    public var bundlePath: String?

    /// The handler could not be determined (e.g. a file on a network share, which must not be inspected on the main thread).
    public static let unknown = LaunchHandoffTarget(bundleIdentifier: nil, bundlePath: nil)

    public init(bundleIdentifier: String?, bundlePath: String?) {
        self.bundleIdentifier = (bundleIdentifier?.isEmpty ?? true) ? nil : bundleIdentifier
        self.bundlePath = (bundlePath?.isEmpty ?? true) ? nil : bundlePath
    }

    public var isUnknown: Bool { bundleIdentifier == nil && bundlePath == nil }

    func matches(bundleIdentifier: String?, bundlePath: String?) -> Bool {
        if let expected = self.bundleIdentifier, let bundleIdentifier, expected == bundleIdentifier {
            return true
        }
        if let expected = self.bundlePath, let bundlePath, expected == bundlePath {
            return true
        }
        return false
    }
}

/// Decides which app activations belong to items the launcher just opened while staying on screen.
///
/// An app is accepted if it is one of the opened items' apps (for as long as the launcher stays open), or if it
/// activates shortly after any launch: the handler that actually comes forward can differ from the one Launch
/// Services reports (e.g. a browser-picker app forwarding a link), and the handler is unknown for files on slow volumes.
struct LaunchHandoff: Equatable {
    /// Any activation this soon after a launch is assumed to come from it.
    static let gracePeriod: TimeInterval = 3
    /// Longer grace when the opened item's app is unknown, so a slow-starting handler does not close the launcher.
    static let unknownTargetGracePeriod: TimeInterval = 10

    private(set) var targets: [LaunchHandoffTarget] = []
    private(set) var graceDeadline: Date = .distantPast

    mutating func add(_ target: LaunchHandoffTarget, now: Date) {
        if !target.isUnknown, !targets.contains(target) {
            targets.append(target)
        }
        let grace = target.isUnknown ? Self.unknownTargetGracePeriod : Self.gracePeriod
        graceDeadline = max(graceDeadline, now.addingTimeInterval(grace))
    }

    func accepts(bundleIdentifier: String?, bundlePath: String?, now: Date) -> Bool {
        if now <= graceDeadline {
            return true
        }
        return targets.contains { $0.matches(bundleIdentifier: bundleIdentifier, bundlePath: bundlePath) }
    }
}
