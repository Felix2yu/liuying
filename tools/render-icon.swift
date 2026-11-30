// 生成留影的 .icns。
//
// 用法：
//   swiftc -O tools/render-icon.swift -o /tmp/render-icon
//   /tmp/render-icon .build/liuying.iconset
//   iconutil -c icns .build/liuying.iconset -o Resources/liuying.icns
//
// 为什么用 CoreGraphics 而不是 ImageMagick / SVG 转换：本机实测 ImageMagick
// 处理渐变和描边时会静默出错，而 CG 画出来的就是最终像素。
//
// 设计：深蓝圆角方块 + 冰蓝影像框，框内尖角山形与太阳（被截住的画面），
// 框下两条逐渐变淡的横向尾迹（画面下落的动势）。意象是「流动的影像被截住」。

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let iconsetNames: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

let design: CGFloat = 1024
let inset: CGFloat = 64
let contentRect = CGRect(x: inset, y: inset, width: design - inset * 2, height: design - inset * 2)
let cornerRadius: CGFloat = 210

func makeContext(pixels: Int) -> CGContext? {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let context = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    let scale = CGFloat(pixels) / design
    context.scaleBy(x: scale, y: scale)
    // 翻转成「左上角为原点、y 向下」，画图时更直观。
    context.translateBy(x: 0, y: design)
    context.scaleBy(x: 1, y: -1)
    return context
}

/// 设计稿在 200×200 坐标系里画，等比映射到 contentRect（896×896）。
/// 这样预览（SVG）与最终像素用同一组坐标，改一处即可。
let previewCanvas: CGFloat = 200
let previewScale: CGFloat = (design - inset * 2) / previewCanvas
func P(_ v: CGFloat) -> CGFloat { inset + v * previewScale }
func L(_ v: CGFloat) -> CGFloat { v * previewScale }

func draw() -> CGContext? {
    guard let context = makeContext(pixels: Int(design)) else { return nil }

    let squircle = CGPath(
        roundedRect: contentRect,
        cornerWidth: L(43), cornerHeight: L(43), transform: nil
    )

    context.saveGState()
    // makeContext 已翻成 y 向下，这里再翻一次使 y 向上，与 SVG 预览一致：
    // 预览里尾迹在框下方、山峰朝上，最终像素必须同向。
    context.translateBy(x: 0, y: design)
    context.scaleBy(x: 1, y: -1)
    context.addPath(squircle)
    context.clip()

    // 底色：深蓝
    context.setFillColor(CGColor(red: 13/255, green: 27/255, blue: 42/255, alpha: 1))
    context.fill(contentRect)

    // 影像框：冰蓝描边 + 略深的蓝底
    let frame = CGRect(x: P(46), y: P(63), width: L(108), height: L(74))
    let framePath = CGPath(
        roundedRect: frame, cornerWidth: L(9), cornerHeight: L(9), transform: nil
    )
    context.addPath(framePath)
    context.setFillColor(CGColor(red: 20/255, green: 48/255, blue: 74/255, alpha: 1))
    context.fillPath()
    context.addPath(framePath)
    context.setStrokeColor(CGColor(red: 100/255, green: 210/255, blue: 255/255, alpha: 1))
    context.setLineWidth(L(6))
    context.strokePath()

    // 太阳：框内偏右上，与山形留出间隙
    let sun = CGRect(x: P(136 - 9), y: P(86 - 9), width: L(18), height: L(18))
    context.addPath(CGPath(ellipseIn: sun, transform: nil))
    context.setFillColor(CGColor(red: 100/255, green: 210/255, blue: 255/255, alpha: 1))
    context.fillPath()

    // 山形：尖角折线，不与太阳相接
    let mountain = CGMutablePath()
    mountain.move(to: CGPoint(x: P(54), y: P(126)))
    mountain.addLine(to: CGPoint(x: P(84), y: P(104)))
    mountain.addLine(to: CGPoint(x: P(106), y: P(118)))
    mountain.addLine(to: CGPoint(x: P(126), y: P(102)))
    mountain.addLine(to: CGPoint(x: P(154), y: P(122)))
    mountain.addLine(to: CGPoint(x: P(154), y: P(130)))
    mountain.addLine(to: CGPoint(x: P(54), y: P(130)))
    mountain.closeSubpath()
    context.addPath(mountain)
    context.setFillColor(CGColor(red: 100/255, green: 210/255, blue: 255/255, alpha: 0.85))
    context.fillPath()

    // 两条尾迹：越往下越淡，表达画面下落的动势
    let trails: [(x: CGFloat, y: CGFloat, w: CGFloat, alpha: CGFloat)] = [
        (62, 149, 77, 0.75),
        (71, 167, 58, 0.45),
    ]
    for trail in trails {
        let rect = CGRect(x: P(trail.x), y: P(trail.y), width: L(trail.w), height: L(6))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: L(3), cornerHeight: L(3), transform: nil))
        context.setFillColor(CGColor(red: 100/255, green: 210/255, blue: 255/255, alpha: trail.alpha))
        context.fillPath()
    }

    context.restoreGState()

    // 一圈很淡的内描边，让图标在浅色背景上也有轮廓
    context.addPath(squircle)
    context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.10))
    context.setLineWidth(6)
    context.strokePath()

    return context
}

// MARK: - 输出

guard CommandLine.arguments.count >= 2 else {
    print("用法：render-icon <输出目录>")
    exit(1)
}
let outputDirectory = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)

// 先在高分辨率上画一次，再逐级缩小 —— 比每个尺寸重画更平滑。
guard let master = draw(), let masterImage = master.makeImage() else {
    print("绘制失败")
    exit(1)
}

for entry in iconsetNames {
    guard let context = makeContext(pixels: entry.pixels) else { continue }
    context.interpolationQuality = .high
    context.draw(masterImage, in: CGRect(x: 0, y: 0, width: design, height: design))
    guard let image = context.makeImage() else { continue }
    let url = URL(fileURLWithPath: outputDirectory).appendingPathComponent(entry.name)
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    ) else { continue }
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    print("  \(entry.name)  \(entry.pixels)px")
}

print("完成：\(outputDirectory)")
