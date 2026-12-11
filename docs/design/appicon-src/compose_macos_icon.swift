import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// macOS 版 App 图标：与 iOS 用同一套设计稿图层（19:364 记号 / 19:367 印章 / 19:368 印文），
// 只做「摆层 + 裁 macOS 形状 + 缩放输出」，不重画任何图形。
//
// 与 iOS 版的唯一差别是**形状与留白**：
//   iOS —— 整幅纸铺满 1024²，无 alpha（系统遮罩负责裁形状，见 compose_paper_icon.swift）；
//   macOS —— 系统不遮罩，形状要自己画：1024² 画布上放 824×824 圆角矩形（四周 100pt 透明留白），
//            圆角 185.4（约 22.5% of shape，接近 macOS Big Sur 图标的圆角比例），
//            纸面、记号、印章按设计稿比例整体缩放进这个形状里。
//
// 图层来源：Ardot 设计稿 https://ardot.tencent.com/file/746972112461422
//   19:364 一笔墨·主体 (300,270) 430×430
//   19:367 朱砂小印   (740,740)  72×72
//   19:368 印文       (754,750)  40×57
//   19:363 纸面板     (152,152) 720×720 r160
// 图层按 scale=2 导出，故绘制尺寸用设计稿原值即等比缩回 1×。
//
// 用法：swift compose_macos_icon.swift <outDir>
//   outDir 下生成 AppIcon.appiconset/{icon_*.png, Contents.json}

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let here = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()

let paperColor = CGColor(srgbRed: 0xF2 / 255, green: 0xF0 / 255, blue: 0xEA / 255, alpha: 1)
let canvas = 1024.0
let shapeInset = 100.0
let shapeSize = 824.0
let cornerRadius = 185.4

func load(_ name: String) -> CGImage {
    let url = here.appendingPathComponent(name)
    let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
    return CGImageSourceCreateImageAtIndex(src, 0, nil)!
}

let mark = load("layer-mark.png")
let seal = load("layer-seal.png")
let sealText = load("layer-sealtext.png")

func makeContext(size: Int, alpha: Bool) -> CGContext {
    let info = alpha
        ? CGImageAlphaInfo.premultipliedLast.rawValue
        : CGImageAlphaInfo.noneSkipLast.rawValue
    return CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                     bitmapInfo: info)!
}

// MARK: - 主图（1024²，透明外底 + 圆角纸面）

let master = makeContext(size: Int(canvas), alpha: true)
master.setAllowsAntialiasing(true)
master.interpolationQuality = .high

let shape = CGRect(x: shapeInset, y: shapeInset, width: shapeSize, height: shapeSize)
let path = CGPath(roundedRect: shape, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
master.addPath(path)
master.clip()
master.setFillColor(paperColor)
master.fill(shape)

// 设计稿「左上角原点」→ CoreGraphics 左下原点
func draw(_ img: CGImage, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
    master.draw(img, in: CGRect(x: x, y: canvas - (y + h), width: w, height: h))
}

// 纸面板 720 → 形状 824，记号与印章按同一 k 跟随纸面等比缩放（只放大不改摆位）
let panelOrigin = 152.0
let panelSize = 720.0
let k = shapeSize / panelSize
func m(_ v: Double) -> Double { shapeInset + (v - panelOrigin) * k }

draw(mark, m(300), m(270), 430 * k, 430 * k)
draw(seal, m(740), m(740), 72 * k, 72 * k)
draw(sealText, m(754), m(750), 40 * k, 57 * k)

guard let masterImage = master.makeImage() else {
    fatalError("master image failed")
}

// MARK: - 输出各尺寸

let iconDir = outDir.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
try? FileManager.default.createDirectory(at: iconDir, withIntermediateDirectories: true)

struct Entry {
    let name: String
    let pixels: Int
    let idiom: String
    let size: String
    let scale: String
}

let entries: [Entry] = [
    .init(name: "icon_16x16.png", pixels: 16, idiom: "mac", size: "16x16", scale: "1x"),
    .init(name: "icon_16x16@2x.png", pixels: 32, idiom: "mac", size: "16x16", scale: "2x"),
    .init(name: "icon_32x32.png", pixels: 32, idiom: "mac", size: "32x32", scale: "1x"),
    .init(name: "icon_32x32@2x.png", pixels: 64, idiom: "mac", size: "32x32", scale: "2x"),
    .init(name: "icon_128x128.png", pixels: 128, idiom: "mac", size: "128x128", scale: "1x"),
    .init(name: "icon_128x128@2x.png", pixels: 256, idiom: "mac", size: "128x128", scale: "2x"),
    .init(name: "icon_256x256.png", pixels: 256, idiom: "mac", size: "256x256", scale: "1x"),
    .init(name: "icon_256x256@2x.png", pixels: 512, idiom: "mac", size: "256x256", scale: "2x"),
    .init(name: "icon_512x512.png", pixels: 512, idiom: "mac", size: "512x512", scale: "1x"),
    .init(name: "icon_512x512@2x.png", pixels: 1024, idiom: "mac", size: "512x512", scale: "2x"),
    .init(name: "icon_1024x1024.png", pixels: 1024, idiom: "mac", size: "1024x1024", scale: "1x")
]

for entry in entries {
    let ctx = makeContext(size: entry.pixels, alpha: true)
    ctx.interpolationQuality = .high
    ctx.draw(masterImage, in: CGRect(x: 0, y: 0, width: entry.pixels, height: entry.pixels))
    guard let image = ctx.makeImage() else { continue }
    let dest = CGImageDestinationCreateWithURL(
        iconDir.appendingPathComponent(entry.name) as CFURL,
        UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

// MARK: - Contents.json

var images: [String] = []
for entry in entries {
    images.append("""
    {
      "filename" : "\(entry.name)",
      "idiom" : "\(entry.idiom)",
      "scale" : "\(entry.scale)",
      "size" : "\(entry.size)"
    }
""")
}
let json = """
{
  "images" : [
    \(images.joined(separator: ",\n"))
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
try json.write(to: iconDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

print("wrote \(entries.count) icon files + Contents.json → \(iconDir.path)")
