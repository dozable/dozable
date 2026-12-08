import Foundation
import IOKit

/// 819 — whether someone is plausibly watching this terminal (the owner, 2026-12-08: "the animation should not run if
/// noone is watching"). The not-running panel's wordmark animates only while this says yes; otherwise it stands still.
///
/// Read only, from the Mac's own registry (IOKit, confined to this file by the audit): the person's idle time (`HIDIdleTime`
/// of `IOHIDSystem`, nanoseconds since the last keyboard, pointer or touch input anywhere) and this login's console session
/// (`IOConsoleUsers` on the registry's root: on the console, screen locked). Nothing is written, nothing asked.
enum Watching {
    struct Mac: Equatable {
        /// Seconds since the person last touched any input device (nil: not known).
        var idle: TimeInterval?
        /// This user's session is the console's (nil: not known).
        var onConsole: Bool?
        /// The screen is locked (nil: not known).
        var locked: Bool?
    }

    /// The person is away after this long without any input anywhere on the Mac.
    static let idleLimit: TimeInterval = 90
    /// Without a keypress in THIS terminal for this long, it stops (a terminal that never reports focus).
    static let keyLimit: TimeInterval = 300

    /// Animate now? (pure — `WatchingTests`)
    /// - `motion`: the `ui.motion` setting (`reduced`: never; `always`: whenever it shows).
    /// - `animatable`: colour of 256 or more, and the wordmark is on screen.
    /// - `focused`: the terminal's last focus report (nil: it never sent one).
    /// - `sinceKey`: seconds since the last key typed in this terminal (or since the panel showed).
    static func animate(motion: String, animatable: Bool, focused: Bool?, sinceKey: TimeInterval, mac: Mac) -> Bool {
        guard motion != "reduced", animatable else { return false }
        if motion == "always" { return true }                // a recording or a demo: whoever watches
        if focused == false { return false }
        if mac.locked == true || mac.onConsole == false { return false }
        if let idle = mac.idle, idle > idleLimit { return false }
        return sinceKey <= keyLimit
    }

    /// The Mac's state now (each part nil when it cannot be read).
    static func read() -> Mac {
        Mac(idle: hidIdle(), onConsole: console()?.onConsole, locked: console()?.locked)
    }

    private static func hidIdle() -> TimeInterval? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let v = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let n = v as? NSNumber else { return nil }
        return n.doubleValue / 1_000_000_000
    }

    private static func console() -> (onConsole: Bool?, locked: Bool?)? {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/")
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        guard let v = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let users = v as? [[String: Any]] else { return nil }
        let uid = getuid()
        guard let me = users.first(where: { ($0["kCGSSessionUserIDKey"] as? NSNumber)?.uint32Value == uid }) else { return (false, nil) }
        return ((me["kCGSSessionOnConsoleKey"] as? NSNumber)?.boolValue, (me["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false)
    }
}
