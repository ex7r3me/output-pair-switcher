import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let side = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let canvas = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8,
    bytesPerRow: side * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255,
        green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: alpha
    )
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func stroke(_ path: CGPath, color: CGColor, width: CGFloat) {
    canvas.addPath(path)
    canvas.setStrokeColor(color)
    canvas.setLineWidth(width)
    canvas.setLineJoin(.round)
    canvas.setLineCap(.round)
    canvas.strokePath()
}

let tile = rounded(72, 72, 880, 880, radius: 194)
canvas.saveGState()
canvas.setShadow(offset: CGSize(width: 0, height: -19), blur: 29, color: color(0x020919, alpha: 0.30))
canvas.setFillColor(color(0x0C203A))
canvas.addPath(tile)
canvas.fillPath()
canvas.restoreGState()

canvas.saveGState()
canvas.addPath(tile)
canvas.clip()
let enamel = CGGradient(colorsSpace: space, colors: [color(0x244D68), color(0x132A46), color(0x0B172D)] as CFArray, locations: [0, 0.5, 1])!
canvas.drawLinearGradient(enamel, start: CGPoint(x: 125, y: 920), end: CGPoint(x: 865, y: 120), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
stroke(rounded(75, 75, 874, 874, radius: 191), color: color(0xACDBF2, alpha: 0.25), width: 5)
canvas.restoreGState()

let ivory = color(0xF5FAFC)
let mint = color(0x7DF3CF)

// Headphone arch and ear cups.
let headband = CGMutablePath()
headband.move(to: CGPoint(x: 211, y: 490))
headband.addLine(to: CGPoint(x: 211, y: 539))
headband.addCurve(to: CGPoint(x: 404, y: 539), control1: CGPoint(x: 211, y: 668), control2: CGPoint(x: 404, y: 668))
headband.addLine(to: CGPoint(x: 404, y: 490))
stroke(headband, color: ivory, width: 35)
canvas.setFillColor(ivory)
canvas.addPath(rounded(197, 407, 69, 108, radius: 24))
canvas.addPath(rounded(349, 407, 69, 108, radius: 24))
canvas.fillPath()

// Loudspeaker cone and two sound arcs.
let speaker = CGMutablePath()
speaker.move(to: CGPoint(x: 630, y: 475))
speaker.addLine(to: CGPoint(x: 685, y: 475))
speaker.addLine(to: CGPoint(x: 752, y: 417))
speaker.addLine(to: CGPoint(x: 752, y: 613))
speaker.addLine(to: CGPoint(x: 685, y: 555))
speaker.addLine(to: CGPoint(x: 630, y: 555))
speaker.closeSubpath()
stroke(speaker, color: ivory, width: 30)
for radius in [51.0, 93.0] {
    let wave = CGMutablePath()
    wave.addArc(center: CGPoint(x: 751, y: 515), radius: radius, startAngle: -.pi / 4, endAngle: .pi / 4, clockwise: false)
    stroke(wave, color: ivory, width: 23)
}

// Opposing arrows connect the two destinations.
let arrows = CGMutablePath()
arrows.move(to: CGPoint(x: 459, y: 545))
arrows.addLine(to: CGPoint(x: 568, y: 545))
arrows.move(to: CGPoint(x: 541, y: 573))
arrows.addLine(to: CGPoint(x: 570, y: 545))
arrows.addLine(to: CGPoint(x: 541, y: 517))
arrows.move(to: CGPoint(x: 568, y: 481))
arrows.addLine(to: CGPoint(x: 459, y: 481))
arrows.move(to: CGPoint(x: 486, y: 509))
arrows.addLine(to: CGPoint(x: 457, y: 481))
arrows.addLine(to: CGPoint(x: 486, y: 453))
stroke(arrows, color: mint, width: 20)

// Two pairs of channel LEDs.
for (i, x) in [451, 491, 533, 573].enumerated() {
    canvas.setFillColor(i < 2 ? mint : color(0x5E859D))
    canvas.fillEllipse(in: CGRect(x: x - 9, y: 310, width: 18, height: 18))
}

guard CommandLine.arguments.count == 2,
      let destination = CGImageDestinationCreateWithURL(
        URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, UTType.png.identifier as CFString, 1, nil
      ),
      let image = canvas.makeImage() else {
    fatalError("Usage: swift scripts/draw-app-icon.swift PATH.png")
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("Could not write icon PNG") }
