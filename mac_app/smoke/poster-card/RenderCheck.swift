import AppKit
import SwiftUI
import SwiftDownloadCore

/// Native synthetic-only rendering. No website, user media, database or playback.
@main struct RenderCheck {
    @MainActor static func main() {
        _ = NSApplication.shared
        let badge = SDPosterBadge(primary: "83 集", secondary: "已收藏")
        let metadata = SDDramaCardMetadata(playCount: 274000, tags: "冒险 / 剧情")
        func render(_ scheme: ColorScheme, _ backdrop: Color, _ width: CGFloat,
                    _ badge: SDPosterBadge? = badge, update: Bool = false, selection: Bool? = nil) -> NSBitmapImageRep {
            let view = MacPosterCard(title: "测试剧集", metadata: metadata, badge: badge,
                                     showsUpdateBorder: update, selection: selection, action: {})
                .background(backdrop)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.proposedSize = ProposedViewSize(width: width, height: nil)
            renderer.scale = 1
            guard let image = renderer.cgImage else { fatalError("Native poster render failed") }
            return NSBitmapImageRep(cgImage: image)
        }
        func color(_ image: NSBitmapImageRep, x: Int, y: Int) -> NSColor {
            image.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
        }
        func near(_ a: NSColor, _ b: NSColor) -> Bool {
            max(abs(a.redComponent-b.redComponent), abs(a.greenComponent-b.greenComponent),
                abs(a.blueComponent-b.blueComponent), abs(a.alphaComponent-b.alphaComponent)) < 0.012
        }
        var themeSamples: [NSColor] = []
        for scheme: ColorScheme in [.light, .dark] {
            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
            NSApp.appearance = appearance
            appearance.performAsCurrentDrawingAppearance {
                let a = render(scheme, .white, 116)
                let b = render(scheme, .black, 220)
                precondition(a.pixelsWide == 150 && b.pixelsWide == 150, "Card width must not depend on parent")
                precondition(a.pixelsHigh == 263 && b.pixelsHigh == 263, "Stable cover and text dimensions")
                // Compare the whole visible card interior, excluding antialiased rounded corners.
                for x in 10..<140 {
                    for y in 10..<(a.pixelsHigh - 10) {
                        precondition(near(color(a, x: x, y: y), color(b, x: x, y: y)),
                                     "Host background leaked into card: \(x),\(y)")
                    }
                }
                let empty = render(scheme, .black, 150, nil)
                let downloaded = render(scheme, .black, 150, .downloaded(countText: "24 集", sizeText: "1.1 GB"), selection: true)
                let rec = render(scheme, .black, 150, .recommendation(status: "新", access: nil))
                let updated = render(scheme, .black, 150, badge, update: true)
                for image in [empty, downloaded, rec, updated] {
                    precondition(image.pixelsWide == a.pixelsWide && image.pixelsHigh == a.pixelsHigh,
                                 "State or badge changed card geometry")
                }
                themeSamples.append(color(a, x: 135, y: a.pixelsHigh - 14))
                print("Native \(scheme) poster: \(a.pixelsWide)×\(a.pixelsHigh); host independence and badge/state geometry passed")
            }
        }
        precondition(!near(themeSamples[0], themeSamples[1]), "Light/dark card surfaces must differ")
    }
}
