// 从 tools/icon-source.jpg 裁出铺满画面的 1024x1024 App 图标（无 alpha）。
// 用法：swift tools/make_icon.swift [源图] [输出 PNG]
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let sourcePath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : root.appendingPathComponent("tools/icon-source.jpg").path
let outputPath = CommandLine.arguments.count > 2
    ? CommandLine.arguments[2]
    : root.appendingPathComponent("Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png").path

guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: sourcePath) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fputs("failed to read source icon: \(sourcePath)\n", stderr)
    exit(1)
}

// 裁掉原图四周的白色留白与阴影，让液态玻璃主体贴合系统图标圆角蒙版。
let scaleX = CGFloat(image.width) / 1254.0
let scaleY = CGFloat(image.height) / 1254.0
let crop = CGRect(x: 144 * scaleX, y: 140 * scaleY, width: 958 * scaleX, height: 958 * scaleY)
guard let cropped = image.cropping(to: crop) else {
    fputs("failed to crop source icon\n", stderr)
    exit(1)
}

let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                              bytesPerRow: 0, space: colorSpace,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { exit(1) }
context.interpolationQuality = .high
context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
context.fill(CGRect(x: 0, y: 0, width: size, height: size))
context.draw(cropped, in: CGRect(x: 0, y: 0, width: size, height: size))

guard let outputImage = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outputPath) as CFURL,
                                                        UTType.png.identifier as CFString, 1, nil) else {
    exit(1)
}
CGImageDestinationAddImage(destination, outputImage, nil)
guard CGImageDestinationFinalize(destination) else { exit(1) }
print("wrote \(outputPath)")
