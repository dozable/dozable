import Foundation

// 791.B4: the menu comes back at login by default. Once `doz app install` (or onboarding) has put the app in Applications
// and it is opened there, its first launch registers the APP ITSELF with SMAppService (`mainApp` — never the agent: the
// daemon's Start at Login stays a click) unless the person has chosen already, and remembers that choice. "Open Menu at
// Login" in the menu is the opt-out (and System Settings › Login Items: a menu removed there stays removed). The dev
// flavour never registers anything (`RefusingLoginItemService`), and a test run only ever gets the recording service.

/// The person's choice, kept in the app's own preferences (each flavour its own domain).
public enum OpenAtLoginChoice: String, Equatable, Sendable {
    case on, off
}

/// Where the choice is kept: the app's UserDefaults; a test's in memory.
public protocol OpenAtLoginPreference: Sendable {
    func choice() -> OpenAtLoginChoice?
    func set(_ c: OpenAtLoginChoice)
}

public struct UserDefaultsOpenAtLogin: OpenAtLoginPreference {
    public static let key = "DozableOpenAtLogin"
    public init() {}
    public func choice() -> OpenAtLoginChoice? { UserDefaults.standard.string(forKey: Self.key).flatMap(OpenAtLoginChoice.init) }
    public func set(_ c: OpenAtLoginChoice) { UserDefaults.standard.set(c.rawValue, forKey: Self.key) }
}

public final class MemoryOpenAtLogin: OpenAtLoginPreference, @unchecked Sendable {
    private let lock = NSLock()
    private var value: OpenAtLoginChoice?
    public init(_ v: OpenAtLoginChoice? = nil) { value = v }
    public func choice() -> OpenAtLoginChoice? { lock.withLock { value } }
    public func set(_ c: OpenAtLoginChoice) { lock.withLock { value = c } }
}

public enum OpenAtLogin {
    /// What the app does at its launch.
    public enum Step: Equatable, Sendable {
        /// Nothing (the dev app, a copy outside Applications, or the choice is kept as it is).
        case none
        /// Register the app (`mainApp`) and remember "on" — the default, when no choice was made yet.
        case register
        /// Remember this choice (no registration): the app was registered already (by Start at Login, say) → on; the
        /// person removed it in System Settings → off.
        case remember(OpenAtLoginChoice)
    }

    /// The launch's decision.
    public static func atLaunch(choice: OpenAtLoginChoice?, mainApp: LoginServiceStatus, stablePlace: Bool, isDev: Bool) -> Step {
        if isDev || !stablePlace { return .none }
        switch choice {
        case nil:
            return mainApp.registered ? .remember(.on) : .register
        case .on?:
            // Removed in System Settings › Login Items since: the person's choice — never registered again by itself.
            return mainApp == .notRegistered ? .remember(.off) : .none
        case .off?:
            return .none
        }
    }

    /// After Start at Login was turned off (which unregisters the agent and the app): the menu still comes back at
    /// login when the person's choice is "on" — Start at Login is the daemon's, Open Menu at Login the menu's.
    public static func afterStartAtLoginOff(choice: OpenAtLoginChoice?) -> Bool { choice == .on }
}
