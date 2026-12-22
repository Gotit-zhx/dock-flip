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

guard let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
    fputs("Failed to initialize sRGB color space\n", stderr)
    exit(1)
}

let parentDir = outputURL.deletingLastPathComponent()
try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

func renderScaledImage(from master: CGImage, pixels: Int) -> CGImage? {
    if master.width == pixels && master.height == pixels {
        return master
    }
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGBColorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        return nil
    }
    ctx.interpolationQuality = .high
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: CGFloat(pixels), height: CGFloat(pixels)))
    return ctx.makeImage()
}

// The 32 px representation belongs to two different slots, 16pt @2x and 32pt @1x.
// Let iconutil preserve their scale metadata along with the 64 px Retina image.
let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let iconset = temp.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temp) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 1 ? "" : "@2x"
        let url = iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        guard let image = renderScaledImage(from: masterImage, pixels: points * scale),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
    }
}

let encoder = Process()
encoder.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
encoder.arguments = ["-c", "icns", iconset.path, "-o", outputURL.path]
try encoder.run()
encoder.waitUntilExit()
guard encoder.terminationStatus == 0 else {
    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: outputURL.path])
}
