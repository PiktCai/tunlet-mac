import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let width = 640, height = 280
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: width * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.setFillColor(CGColor(red: 0.965, green: 0.975, blue: 0.980, alpha: 1))
context.fill(CGRect(x: 0, y: 0, width: width, height: height))
// A single small directional glyph between the real Finder icons.
context.setStrokeColor(CGColor(red: 0.18, green: 0.42, blue: 0.46, alpha: 1))
context.setLineWidth(5)
context.setLineCap(.round)
context.setLineJoin(.round)
context.move(to: CGPoint(x: 286, y: 160))
context.addLine(to: CGPoint(x: 354, y: 160))
context.move(to: CGPoint(x: 335, y: 179))
context.addLine(to: CGPoint(x: 354, y: 160))
context.addLine(to: CGPoint(x: 335, y: 141))
context.strokePath()
guard CommandLine.arguments.count == 2, let image = context.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { exit(1) }
