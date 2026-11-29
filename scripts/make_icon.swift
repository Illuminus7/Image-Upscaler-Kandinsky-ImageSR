// Renders the app icon, a 1024×1024 PNG with a transparent surround, in the macOS icon shape
// (an 824-point continuous-corner square centred on the canvas, with a soft shadow).
//
// The picture is a small Kandinsky-style composition: concentric circles, a triangle, a diagonal
// line and a few satellites on a midnight ground. The left half of the circles is drawn in coarse
// pixels and the right half smooth: the upscale, in one image.
//
// Usage: swift scripts/make_icon.swift <output.png>
import AppKit
import CoreGraphics
import SwiftUI

let canvas: CGFloat = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let cobalt = rgb(0x3D6FE0), yellow = rgb(0xF8C64A), vermilion = rgb(0xE24A2C)
let ink = rgb(0x12102B), cream = rgb(0xF4ECDA), rose = rgb(0xD8478C), teal = rgb(0x2DB3A0)

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(canvas), height: Int(canvas), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Draw in top-left coordinates.
ctx.translateBy(x: 0, y: canvas)
ctx.scaleBy(x: 1, y: -1)

let shape = RoundedRectangle(cornerRadius: 185, style: .continuous).path(in: body).cgPath

// Shadow under the tile (the only thing outside the shape, and it fades to nothing).
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: 10), blur: 28, color: rgb(0x000000, 0.45))
ctx.addPath(shape)
ctx.setFillColor(ink)
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(shape)
ctx.clip()

// Ground: midnight indigo, lighter at the top, with a warm glow behind the circles.
let ground = CGGradient(colorsSpace: space, colors: [rgb(0x2A2563), rgb(0x16133A), rgb(0x0B0A1E)] as CFArray,
                        locations: [0, 0.55, 1])!
ctx.drawLinearGradient(ground, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
let glow = CGGradient(colorsSpace: space, colors: [rgb(0x6A5BD6, 0.45), rgb(0x6A5BD6, 0)] as CFArray,
                      locations: [0, 1])!
let center = CGPoint(x: 468, y: 560)
ctx.drawRadialGradient(glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 420, options: [])

// A faint yellow arc sweeping across the top left.
ctx.setStrokeColor(rgb(0xF8C64A, 0.8))
ctx.setLineWidth(9)
ctx.setLineCap(.round)
ctx.addArc(center: CGPoint(x: 640, y: 700), radius: 470, startAngle: .pi * 1.08, endAngle: .pi * 1.38, clockwise: false)
ctx.strokePath()

// Triangle, cream, top right; drawn before the circles so the outer ring overlaps it.
ctx.setFillColor(cream)
ctx.move(to: CGPoint(x: 610, y: 168))
ctx.addLine(to: CGPoint(x: 868, y: 236))
ctx.addLine(to: CGPoint(x: 700, y: 430))
ctx.closePath()
ctx.fillPath()

let rings: [(CGFloat, CGColor)] = [(262, cobalt), (196, yellow), (128, vermilion), (58, ink)]

func drawRings(in context: CGContext, scale: CGFloat, origin: CGPoint) {
    for (radius, color) in rings {
        let r = radius * scale
        context.setFillColor(color)
        context.fillEllipse(in: CGRect(x: origin.x - r, y: origin.y - r, width: 2 * r, height: 2 * r))
    }
}

// Left half: the rings rendered at 1/38 size and blown up with nearest-neighbour sampling.
let cell: CGFloat = 38
let lowSize = Int(ceil(2 * 262 / cell)) + 2
let low = CGContext(data: nil, width: lowSize, height: lowSize, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
low.setShouldAntialias(false)
drawRings(in: low, scale: 1 / cell, origin: CGPoint(x: CGFloat(lowSize) / 2, y: CGFloat(lowSize) / 2))
let pixelated = low.makeImage()!
ctx.saveGState()
ctx.clip(to: CGRect(x: 0, y: 0, width: center.x, height: canvas))
ctx.interpolationQuality = .none
let span = CGFloat(lowSize) * cell
ctx.draw(pixelated, in: CGRect(x: center.x - span / 2, y: center.y - span / 2, width: span, height: span))
ctx.restoreGState()

// Right half: the same rings, smooth.
ctx.saveGState()
ctx.clip(to: CGRect(x: center.x, y: 0, width: canvas, height: canvas))
drawRings(in: ctx, scale: 1, origin: center)
ctx.restoreGState()

// The seam between the two halves.
ctx.setStrokeColor(rgb(0xFFFFFF, 0.9))
ctx.setLineWidth(5)
ctx.setLineCap(.round)
ctx.move(to: CGPoint(x: center.x, y: center.y - 300))
ctx.addLine(to: CGPoint(x: center.x, y: center.y + 300))
ctx.strokePath()

// Diagonal line across the composition.
ctx.setStrokeColor(cream)
ctx.setLineWidth(13)
ctx.move(to: CGPoint(x: 200, y: 300))
ctx.addLine(to: CGPoint(x: 880, y: 870))
ctx.strokePath()

// Satellites.
ctx.setFillColor(rose)
ctx.fillEllipse(in: CGRect(x: 772, y: 610, width: 86, height: 86))
ctx.setFillColor(teal)
ctx.fillEllipse(in: CGRect(x: 214, y: 192, width: 52, height: 52))
ctx.setFillColor(yellow)
ctx.fillEllipse(in: CGRect(x: 812, y: 470, width: 30, height: 30))
ctx.setStrokeColor(cream)
ctx.setLineWidth(6)
ctx.strokeEllipse(in: CGRect(x: 170, y: 800, width: 58, height: 58))

// A soft top highlight and a thin inner edge, as macOS icons have.
let sheen = CGGradient(colorsSpace: space, colors: [rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)] as CFArray,
                       locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 420), options: [])
ctx.restoreGState()

ctx.addPath(shape)
ctx.setStrokeColor(rgb(0xFFFFFF, 0.14))
ctx.setLineWidth(3)
ctx.strokePath()

let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outputPath))
print("Wrote \(outputPath)")
