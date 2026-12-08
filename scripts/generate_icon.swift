import AppKit
import CoreGraphics
import Foundation
import ImageIO

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate_icon.swift <output_icns_path> [source_png_path]\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let scriptDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let defaultSourceURL = scriptDir.deletingLastPathComponent().appendingPathComponent("Resources/AppIcon.png")
let sourceURL = CommandLine.arguments.count >= 3
    ? URL(fileURLWithPath: CommandLine.arguments[2])
    : defaultSourceURL

guard let sourceDataProvider = CGDataProvider(url: sourceURL as CFURL),
      let masterImage = CGImage(
          pngDataProviderSource: sourceDataProvider,
          decode: nil,
          shouldInterpolate: true,
          intent: .defaultIntent
      ) else {
    fputs("Failed to load master icon PNG at \(sourceURL.path)\n", stderr)
    exit(1)
}

let parentDir = outputURL.deletingLastPathComponent()
try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

let sizes = [16, 32, 128, 256, 512, 1024]

func renderScaledImage(from master: CGImage, pixels: Int) -> CGImage? {
    if master.width == pixels && master.height == pixels {
        return master
    }
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        return nil
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.interpolationQuality = .high
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: CGFloat(pixels), height: CGFloat(pixels)))
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
}

guard let dest = CGImageDestinationCreateWithURL(
    outputURL as CFURL,
    "com.apple.icns" as CFString,
    sizes.count,
    nil
) else {
    fputs("Failed to create ICNS destination at \(outputURL.path)\n", stderr)
    exit(1)
}

for px in sizes {
    guard let image = renderScaledImage(from: masterImage, pixels: px) else {
        fputs("Failed to render \(px)x\(px) icon\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(dest, image, nil)
}

guard CGImageDestinationFinalize(dest) else {
    fputs("Failed to finalize ICNS file at \(outputURL.path)\n", stderr)
    exit(1)
}
