import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                        bytesPerRow: size * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.translateBy(x: 0, y: CGFloat(size))
context.scaleBy(x: 1, y: -1)

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func polygon(_ points: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points)
    path.closeSubpath()
    return path
}
func fill(_ shape: CGPath, _ hex: UInt32) {
    context.addPath(shape)
    context.setFillColor(color(hex))
    context.fillPath()
}
func shade(_ shape: CGPath, _ from: UInt32, _ to: UInt32, top: CGFloat, bottom: CGFloat) {
    context.saveGState()
    context.addPath(shape)
    context.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [color(from), color(to)] as CFArray,
                              locations: [0, 1])!
    context.drawLinearGradient(gradient, start: point(512, top), end: point(512, bottom),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}
func arch(_ radius: CGFloat, spring: CGFloat, bottom: CGFloat) -> CGPath {
    let x: CGFloat = 512
    let k = radius * 0.5522847498
    let path = CGMutablePath()
    path.move(to: point(x-radius, bottom))
    path.addLine(to: point(x-radius, spring))
    path.addCurve(to: point(x, spring-radius),
                  control1: point(x-radius, spring-k), control2: point(x-k, spring-radius))
    path.addCurve(to: point(x+radius, spring),
                  control1: point(x+k, spring-radius), control2: point(x+radius, spring-k))
    path.addLine(to: point(x+radius, bottom))
    path.closeSubpath()
    return path
}

// Ivory tile, softly defined perimeter and restrained tonal depth.
let tile = CGRect(x: 64, y: 64, width: 896, height: 896)
let tileShape = CGPath(roundedRect: tile, cornerWidth: 203, cornerHeight: 203, transform: nil)
shade(tileShape, 0xF9F8F3, 0xE7ECE8, top: 64, bottom: 960)
context.saveGState()
context.addPath(tileShape)
context.clip()
context.addPath(CGPath(roundedRect: tile.insetBy(dx: 2, dy: 2),
                       cornerWidth: 201, cornerHeight: 201, transform: nil))
context.setStrokeColor(color(0xFFFFFF, alpha: 0.72))
context.setLineWidth(4)
context.strokePath()

// A single enclosed portal. The small edge highlights and shadows clarify its
// depth, while the simple arch and perspective planes remain legible at 16 px.
let outer = arch(278, spring: 525, bottom: 755)
let inner = arch(205, spring: 525, bottom: 755)
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -9), blur: 14,
                  color: color(0x12363B, alpha: 0.14))
fill(outer, 0x173F43)
context.restoreGState()
shade(outer, 0x236064, 0x143C40, top: 247, bottom: 755)

// A narrow, subtle illuminated rim, clipped to the portal.
context.saveGState()
context.addPath(outer)
context.clip()
let topRim = CGMutablePath()
topRim.move(to: point(237, 518))
topRim.addCurve(to: point(512, 250), control1: point(237, 370), control2: point(362, 250))
topRim.addCurve(to: point(787, 518), control1: point(662, 250), control2: point(787, 370))
context.addPath(topRim)
context.setStrokeColor(color(0xC6E3D8, alpha: 0.24))
context.setLineWidth(5)
context.setLineCap(.round)
context.strokePath()
context.restoreGState()

shade(inner, 0x205C58, 0x12383A, top: 320, bottom: 755)
context.saveGState()
context.addPath(inner)
context.clip()
let ceiling = polygon([point(305, 525), point(305, 320), point(719, 320),
                       point(719, 525), point(606, 550), point(418, 550)])
shade(ceiling, 0x307D76, 0x24635E, top: 320, bottom: 550)
let leftWall = polygon([point(307, 525), point(418, 550), point(418, 632), point(307, 755)])
shade(leftWall, 0x438E83, 0x56A397, top: 525, bottom: 755)
let rightWall = polygon([point(717, 525), point(606, 550), point(606, 632), point(717, 755)])
shade(rightWall, 0x28776F, 0x3F8D83, top: 525, bottom: 755)
shade(arch(94, spring: 550, bottom: 632), 0xF2F8E2, 0xD6EED8, top: 456, bottom: 632)
let floor = polygon([point(418, 632), point(606, 632), point(717, 755), point(307, 755)])
shade(floor, 0xC6E5D5, 0xA9D3C5, top: 632, bottom: 755)
context.restoreGState()
context.restoreGState()

guard CommandLine.arguments.count == 2,
      let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL,
                                                       UTType.png.identifier as CFString, 1, nil) else { exit(1) }
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { exit(1) }
