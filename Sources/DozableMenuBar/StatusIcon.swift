import AppKit
import DozableMenuBarCore

/// 802: the menu bar icon's images — Dozable's own coloured icon, one pair of files per state and menu bar appearance
/// (`Contents/Resources/StatusIcons/<state>-<dark|light>.png` and `@2x`, copied there by Scripts/assemble-app.sh from
/// Resources/MenuBar/StatusIcons). They are NOT template images: macOS repaints a template in one ink, and the state is
/// a colour, so the file drawn for the menu bar's own appearance is chosen here and redrawn when it changes. The size
/// comes from the @2x file (pixels ÷ 2), never a constant; the stopped state's dimming is in its file.
@MainActor
enum StatusIconImages {
    private static var cache: [String: NSImage] = [:]

    /// Whether `appearance` is a dark one (the menu bar's: `button.effectiveAppearance`).
    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// The state's image for a dark or a light menu bar — both scales in one `NSImage` — or nil when the bundle does
    /// not carry it (the bare executable, outside `Dozable.app`).
    static func image(_ icon: MenuIcon, dark: Bool, bundle: Bundle = .main) -> NSImage? {
        file("\(icon.rawValue)-\(dark ? "dark" : "light")", bundle: bundle)
    }

    /// The one-colour fallback (`template`), drawn by macOS in the menu bar's ink.
    static func template(bundle: Bundle = .main) -> NSImage? {
        guard let image = file("template", bundle: bundle)?.copy() as? NSImage else { return nil }
        image.isTemplate = true
        return image
    }

    private static func file(_ name: String, bundle: Bundle) -> NSImage? {
        if let hit = cache[name] { return hit }
        guard let dir = bundle.resourceURL?.appendingPathComponent("StatusIcons", isDirectory: true),
              let double = NSBitmapImageRep.from(dir.appendingPathComponent(name + "@2x.png")) else { return nil }
        let size = NSSize(width: CGFloat(double.pixelsWide) / 2, height: CGFloat(double.pixelsHigh) / 2)
        let image = NSImage(size: size)
        if let single = NSBitmapImageRep.from(dir.appendingPathComponent(name + ".png")) {
            single.size = size
            image.addRepresentation(single)
        }
        double.size = size
        image.addRepresentation(double)
        image.isTemplate = false
        cache[name] = image
        return image
    }
}

private extension NSBitmapImageRep {
    static func from(_ url: URL) -> NSBitmapImageRep? {
        (try? Data(contentsOf: url)).flatMap { NSBitmapImageRep(data: $0) }
    }
}
