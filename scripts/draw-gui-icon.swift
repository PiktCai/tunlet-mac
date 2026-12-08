import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: r, green: g, blue: b, alpha: a)
}
let tile = CGRect(x: 72, y: 72, width: 880, height: 880)
let outline = CGPath(roundedRect: tile, cornerWidth: 202, cornerHeight: 202, transform: nil)
context.saveGState()
context.addPath(outline)
context.clip()
let gradient = CGGradient(colorsSpace: space, colors: [
    color(0.13, 0.30, 0.46), color(0.035, 0.095, 0.20)
] as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 180, y: 900), end: CGPoint(x: 820, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
// Soft inner highlight, no external shadows or text.
context.addPath(outline)
context.setStrokeColor(color(0.78, 0.90, 1, 0.20))
context.setLineWidth(6)
context.strokePath()

// Two offset portal frames form a compact, recognizable tunnel.
let back = CGPath(roundedRect: CGRect(x: 358, y: 343, width: 400, height: 402), cornerWidth: 150, cornerHeight: 150, transform: nil)
context.addPath(back)
context.setStrokeColor(color(0.27, 0.73, 0.73, 0.66))
context.setLineWidth(48)
context.strokePath()
let front = CGPath(roundedRect: CGRect(x: 265, y: 277, width: 400, height: 402), cornerWidth: 150, cornerHeight: 150, transform: nil)
context.setFillColor(color(0.065, 0.19, 0.32))
context.addPath(front)
context.fillPath()
context.addPath(front)
context.setStrokeColor(color(0.57, 0.96, 0.90))
context.setLineWidth(48)
context.strokePath()

// Directional mark in the opening (connection, not a lock or shield).
context.setStrokeColor(color(0.94, 0.99, 1))
context.setLineWidth(46)
context.setLineCap(.round)
context.setLineJoin(.round)
context.move(to: CGPoint(x: 368, y: 478))
context.addLine(to: CGPoint(x: 539, y: 478))
context.move(to: CGPoint(x: 475, y: 542))
context.addLine(to: CGPoint(x: 539, y: 478))
context.addLine(to: CGPoint(x: 475, y: 414))
context.strokePath()
context.restoreGState()

guard CommandLine.arguments.count == 2,
      let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL,
                                                       UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { exit(1) }
