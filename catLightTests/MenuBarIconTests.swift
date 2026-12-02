import AppKit
import SwiftUI
import Testing
import TuyaLocal

@testable import catLight

/// The menu bar cat is drawn in the light's colour (no dot). Pixel checks cover the glyph, the cut-outs and the
/// off state; PNG snapshots of each tint on a light and a dark menu bar go to the test container's tmp.
@MainActor
@Suite("Menu bar icon")
struct MenuBarIconTests {
    static let size = NSSize(width: 27, height: 18)
    /// Glyph coordinates (48×48 artwork): a point inside the body, and the right eye (cut out).
    static let bodyPoint = CGPoint(x: 24, y: 22)
    static let eyePoint = CGPoint(x: 29, y: 24.5)
    static let scale: CGFloat = 18.0 / 48.0

    static func bitmap(of image: NSImage) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 27, pixelsHigh: 18, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.clear.set()
        NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// The pixel under a glyph-space point (the artwork is drawn flipped, so y counts down from the top).
    static func pixel(_ rep: NSBitmapImageRep, at point: CGPoint) -> NSColor {
        let color = rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))
        return color?.usingColorSpace(.sRGB) ?? .clear
    }

    static func nsColor(_ rgb: TuyaLocal.RGBColor) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
    }

    static func outputDir() -> URL { SnapshotTests.outputDir() }

    @Test func aTintedCatIsFilledAndHasNoDot() {
        let image = StatusItemImage.make(tint: NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1), lightMenuBar: false)
        #expect(!image.isTemplate)
        let rep = Self.bitmap(of: image)
        let body = Self.pixel(rep, at: Self.bodyPoint)
        #expect(body.alphaComponent > 0.95)
        #expect(body.redComponent > 0.9 && body.greenComponent < 0.1 && body.blueComponent > 0.9)  // magenta
        // The eyes are about 1.6 pt wide at this size, so their centre is anti-aliased: clearly lighter than the body.
        #expect(Self.pixel(rep, at: Self.eyePoint).alphaComponent < 0.7)
        // The old status dot sat at x 20–26, y 6–12 (image points): nothing is drawn there now.
        let dotArea = rep.colorAt(x: 23, y: 9)?.alphaComponent ?? 0
        #expect(dotArea < 0.05)
    }

    @Test func anOffCatIsATemplateAtHalfOpacity() {
        let image = StatusItemImage.make(tint: nil, lightMenuBar: false)
        #expect(image.isTemplate)
        let body = Self.pixel(Self.bitmap(of: image), at: Self.bodyPoint)
        #expect(body.alphaComponent > 0.4 && body.alphaComponent < 0.6)
    }

    @Test func tintsAreRecognisedAsPaleOrNot() {
        let pale = NSColor(srgbRed: 1, green: 0.98, blue: 0.7, alpha: 1)
        #expect(StatusItemImage.relativeLuminance(pale) > StatusItemImage.paleLuminance)
        #expect(StatusItemImage.relativeLuminance(Self.nsColor(TuyaLocal.RGBColor(kelvin: 6500))) > StatusItemImage.paleLuminance)
        #expect(StatusItemImage.relativeLuminance(Self.nsColor(TuyaLocal.RGBColor(kelvin: 2700))) < StatusItemImage.paleLuminance)
        #expect(StatusItemImage.relativeLuminance(NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)) < StatusItemImage.paleLuminance)
    }

    @Test func snapshotsOfEachTintOnLightAndDarkMenuBars() throws {
        let tints: [NSColor?] = [
            NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1),
            Self.nsColor(TuyaLocal.RGBColor(kelvin: 2700)),
            Self.nsColor(TuyaLocal.RGBColor(kelvin: 6500)),
            NSColor(srgbRed: 1, green: 0.98, blue: 0.7, alpha: 1),
            nil,
        ]
        for (lightBar, background) in [(true, Color(white: 0.92)), (false, Color(white: 0.15))] {
            let images = tints.map { StatusItemImage.make(tint: $0, lightMenuBar: lightBar) }
            let row = HStack(spacing: 24) {
                ForEach(0..<images.count, id: \.self) { index in
                    Image(nsImage: images[index]).scaleEffect(5)
                }
            }
            .padding(40)
            .background(background)
            let renderer = ImageRenderer(content: row)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: Self.outputDir().appendingPathComponent("menubar-tints-\(lightBar ? "light" : "dark").png"))
            #expect(image.width > 0)
        }
    }
}
