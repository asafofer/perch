import AppKit

/// A Claude Duet channel's icon, as Duet's sidebar draws it on a dark window: the channel's glyph (`Aibo2_<glyph>`) from
/// Duet's own asset catalog, its wash (`channelGlyphWash_<glyph>`) filled faintly with the channel's colour and its line
/// (`channelGlyphLine_<glyph>`) in that colour. Read from the installed app, never shipped with Perch.
enum DuetIcons {
    /// Duet's channel colours, as its sidebar draws a channel's line with its window in front. Cactus, heather, mineral, rose
    /// and cornflower were sampled from channels (1.261214), clay from Duet's own accent. The rest are not written anywhere
    /// Perch can read: near matches by name, at the same lightness, until a channel wears one.
    static let colors: [String: NSColor] = [
        "cactus": GrokBotAvatars.hex(0x83C977), "heather": GrokBotAvatars.hex(0xB5AEEE), "mineral": GrokBotAvatars.hex(0x70CBB4),
        "rose": GrokBotAvatars.hex(0xE69AB9), "cornflower": GrokBotAvatars.hex(0x8AB9EF), "clay": GrokBotAvatars.hex(0xE9A075),
        "plum": GrokBotAvatars.hex(0xD29BD6), "ochre": GrokBotAvatars.hex(0xE2C27A), "clover": GrokBotAvatars.hex(0xA6D67E),
        "jade": GrokBotAvatars.hex(0x6FCFC6),
    ]
    static let fallback = NSColor(white: 0.62, alpha: 1)
    static let bundle = "Contents/Resources/AiboPackage_AiboFeatureCore.bundle"

    private static let lock = NSLock()
    nonisolated(unsafe) private static var drawn: [String: String?] = [:]

    /// The avatar key a channel wears: "duet:<glyph>:<colour>", from `Aibo-Channels-Kept`'s `icon` ("Aibo2_heart") and `color`.
    static func look(icon: String, color: String) -> String {
        "duet:" + (icon.hasPrefix("Aibo2_") ? String(icon.dropFirst(6)) : icon) + ":" + color
    }

    /// "heart:mineral" as a PNG data URL, or nil when Duet is not installed or has no such glyph.
    static func dataURL<S: StringProtocol>(_ look: S) -> String? {
        let key = String(look)
        lock.lock(); let hit = drawn[key]; lock.unlock()
        if let hit { return hit }
        let url = draw(key)
        lock.lock(); drawn[key] = .some(url); lock.unlock()
        return url
    }

    private static func draw(_ key: String, px: CGFloat = 96) -> String? {
        let parts = key.split(separator: ":").map(String.init)
        guard parts.count == 2, let app = AppIcons.url("duet"), let b = Bundle(url: app.appendingPathComponent(bundle)),
              let line = b.image(forResource: "channelGlyphLine_" + parts[0]) else { return nil }
        let wash = b.image(forResource: "channelGlyphWash_" + parts[0])
        let color = colors[parts[1]] ?? fallback
        func tint(_ g: NSImage, _ c: NSColor, _ r: NSRect) {
            let one = NSImage(size: r.size, flipped: false) { rr in g.draw(in: rr); c.set(); rr.fill(using: .sourceAtop); return true }
            one.draw(in: r)
        }
        let size = NSSize(width: px, height: px)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let r = NSRect(origin: .zero, size: size)
        if let wash { tint(wash, color.withAlphaComponent(0.28), r) }
        tint(line, color, r)
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return "data:image/png;base64," + png.base64EncodedString()
    }
}
