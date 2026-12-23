#!/usr/bin/env bash
# Generate Keepers.app's icon with CoreGraphics, then pack it with iconutil.
#
# No design dependencies and no committed binaries: the script is the
# reproducible source of the .icns (the same spirit as build_swift_app.sh
# being the distribution format).
#
# Icon: a fan of three photo prints — the kept print forward with a check
# seal — on a blue squircle tile. Shrinkers shares the tile, print and
# landscape language in teal across the Lightfast suite.
#
# Usage: scripts/make_app_icon.sh [output.icns]
set -euo pipefail

OUT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.."; pwd)/dist/AppIcon.icns}"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
ICONSET="${TMP}/AppIcon.iconset"
mkdir -p "${ICONSET}"

cat > "${TMP}/render.swift" <<'EOF'
import CoreGraphics
import ImageIO
import Foundation

let args = CommandLine.arguments
let outPath = args[1]
let pixels = Int(args[2])!

let size = CGFloat(pixels)
let scale = size / 1024.0

let ctx = CGContext(
    data: nil, width: pixels, height: pixels,
    bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
)!

func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: r, green: g, blue: b, alpha: a)
}
func rr(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

// macOS-style squircle tile: 824 pt centred on a 1024 canvas, superellipse n=5.
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
func squirclePath(_ rect: CGRect, n: CGFloat = 5.0, samples: Int = 720) -> CGPath {
    let cx = rect.midX, cy = rect.midY
    let a = rect.width / 2, b = rect.height / 2
    let p = CGMutablePath()
    for i in 0...samples {
        let t = CGFloat(i) / CGFloat(samples) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = cx + a * (ct < 0 ? -1 : 1) * pow(abs(ct), 2 / n)
        let y = cy + b * (st < 0 ? -1 : 1) * pow(abs(st), 2 / n)
        if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
    }
    p.closeSubpath()
    return p
}

let tile = squirclePath(tileRect)

// Keepers blue: bright sky at the top, brand blue, deep indigo at the foot.
let topColor = c(0.36, 0.62, 0.98)
let midColor = c(0.21, 0.45, 0.90)
let bottomColor = c(0.11, 0.29, 0.73)
let glowColor = c(0.62, 0.82, 1.0)

ctx.scaleBy(x: scale, y: scale)
let rgb = CGColorSpaceCreateDeviceRGB()

// Drop shadow under the tile.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 38, color: c(0, 0, 0, 0.34))
ctx.addPath(tile)
ctx.setFillColor(bottomColor)
ctx.fillPath()
ctx.restoreGState()

// Tile fill: vertical gradient + soft radial glow from the top.
ctx.saveGState()
ctx.addPath(tile)
ctx.clip()
let bgGrad = CGGradient(colorsSpace: rgb,
                        colors: [topColor, midColor, bottomColor] as CFArray,
                        locations: [0.0, 0.48, 1.0])!
ctx.drawLinearGradient(bgGrad,
                       start: CGPoint(x: 512, y: 924),
                       end: CGPoint(x: 512, y: 100),
                       options: [])

let glowGrad = CGGradient(colorsSpace: rgb,
                          colors: [glowColor.copy(alpha: 0.55)!, c(1, 1, 1, 0.0)] as CFArray,
                          locations: [0.0, 1.0])!
ctx.drawRadialGradient(glowGrad,
                       startCenter: CGPoint(x: 400, y: 900), startRadius: 0,
                       endCenter: CGPoint(x: 400, y: 900), endRadius: 640,
                       options: [])

// Deepen the bottom corners a little.
let shadeGrad = CGGradient(colorsSpace: rgb,
                           colors: [c(0, 0, 0, 0.0), c(0, 0, 0, 0.20)] as CFArray,
                           locations: [0.55, 1.0])!
ctx.drawLinearGradient(shadeGrad,
                       start: CGPoint(x: 512, y: 700),
                       end: CGPoint(x: 512, y: 100),
                       options: [])
ctx.restoreGState()

// Glass rim: bright top edge, faint dark bottom edge.
ctx.saveGState()
ctx.addPath(tile)
ctx.setStrokeColor(c(1, 1, 1, 0.34))
ctx.setLineWidth(4)
ctx.strokePath()
ctx.restoreGState()

// MARK: Photo print

func drawPhotoPrint(center: CGPoint, width w: CGFloat, rotation deg: CGFloat,
                    border: CGFloat, bottomBorder: CGFloat, shadow: Bool,
                    dim: CGFloat = 0) {
    let h = w * 1.18
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: deg * .pi / 180)
    let card = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
    let cardPath = rr(card, w * 0.085)
    if shadow {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 26, color: c(0, 0, 0, 0.30))
        ctx.addPath(cardPath)
        ctx.setFillColor(c(1, 1, 1))
        ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.addPath(cardPath)
    ctx.setFillColor(c(1, 1, 1))
    ctx.fillPath()

    let photoRect = CGRect(x: card.minX + border, y: card.minY + bottomBorder,
                           width: card.width - 2 * border,
                           height: card.height - border - bottomBorder)
    ctx.saveGState()
    ctx.addPath(rr(photoRect, border * 0.45))
    ctx.clip()
    let sky = CGGradient(colorsSpace: rgb,
                         colors: [c(1.0, 0.90, 0.66), c(1.0, 0.72, 0.50), c(0.97, 0.47, 0.42)] as CFArray,
                         locations: [0.0, 0.55, 1.0])!
    ctx.drawLinearGradient(sky,
                           start: CGPoint(x: photoRect.midX, y: photoRect.maxY),
                           end: CGPoint(x: photoRect.midX, y: photoRect.minY),
                           options: [])
    // Sun
    let sunR = photoRect.width * 0.115
    let sunC = CGPoint(x: photoRect.minX + photoRect.width * 0.70,
                       y: photoRect.minY + photoRect.height * 0.64)
    ctx.setFillColor(c(1.0, 0.96, 0.80))
    ctx.fillEllipse(in: CGRect(x: sunC.x - sunR, y: sunC.y - sunR, width: sunR * 2, height: sunR * 2))
    // Far ridge
    let far = CGMutablePath()
    far.move(to: CGPoint(x: photoRect.minX, y: photoRect.minY))
    far.addLine(to: CGPoint(x: photoRect.minX, y: photoRect.minY + photoRect.height * 0.34))
    far.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.26, y: photoRect.minY + photoRect.height * 0.58))
    far.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.47, y: photoRect.minY + photoRect.height * 0.39))
    far.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.72, y: photoRect.minY + photoRect.height * 0.62))
    far.addLine(to: CGPoint(x: photoRect.maxX, y: photoRect.minY + photoRect.height * 0.42))
    far.addLine(to: CGPoint(x: photoRect.maxX, y: photoRect.minY))
    far.closeSubpath()
    ctx.addPath(far)
    ctx.setFillColor(c(0.36, 0.29, 0.58))
    ctx.fillPath()
    // Near ridge
    let near = CGMutablePath()
    near.move(to: CGPoint(x: photoRect.minX, y: photoRect.minY))
    near.addLine(to: CGPoint(x: photoRect.minX, y: photoRect.minY + photoRect.height * 0.22))
    near.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.20, y: photoRect.minY + photoRect.height * 0.42))
    near.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.40, y: photoRect.minY + photoRect.height * 0.25))
    near.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.62, y: photoRect.minY + photoRect.height * 0.46))
    near.addLine(to: CGPoint(x: photoRect.minX + photoRect.width * 0.82, y: photoRect.minY + photoRect.height * 0.28))
    near.addLine(to: CGPoint(x: photoRect.maxX, y: photoRect.minY + photoRect.height * 0.36))
    near.addLine(to: CGPoint(x: photoRect.maxX, y: photoRect.minY))
    near.closeSubpath()
    ctx.addPath(near)
    ctx.setFillColor(c(0.16, 0.13, 0.36))
    ctx.fillPath()
    ctx.restoreGState()
    if dim > 0 {
        ctx.addPath(cardPath)
        ctx.setFillColor(c(0.06, 0.16, 0.40, dim))
        ctx.fillPath()
    }
    // Paper edge
    ctx.addPath(cardPath)
    ctx.setStrokeColor(c(0, 0, 0, 0.10))
    ctx.setLineWidth(2)
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: Glyphs

func drawSeal(center: CGPoint, radius: CGFloat, symbol: (CGPoint) -> Void) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 16, color: c(0, 0, 0, 0.28))
    ctx.setFillColor(c(1, 1, 1))
    ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                               width: radius * 2, height: radius * 2))
    ctx.restoreGState()
    symbol(center)
}

    // Two more prints behind, dimmed, and the kept print forward.
    drawPhotoPrint(center: CGPoint(x: 324, y: 592), width: 320, rotation: 16,
                   border: 24, bottomBorder: 74, shadow: true, dim: 0.26)
    drawPhotoPrint(center: CGPoint(x: 700, y: 594), width: 320, rotation: -15,
                   border: 24, bottomBorder: 74, shadow: true, dim: 0.26)
    drawPhotoPrint(center: CGPoint(x: 512, y: 478), width: 426, rotation: -3,
                   border: 32, bottomBorder: 98, shadow: true)

    // Kept seal: white circle with a blue check, at the print's lower-right.
    drawSeal(center: CGPoint(x: 708, y: 338), radius: 56) { center in
        let check = CGMutablePath()
        check.move(to: CGPoint(x: center.x - 24, y: center.y + 2))
        check.addLine(to: CGPoint(x: center.x - 6, y: center.y - 17))
        check.addLine(to: CGPoint(x: center.x + 28, y: center.y + 22))
        ctx.addPath(check)
        ctx.setStrokeColor(c(0.16, 0.38, 0.84))
        ctx.setLineWidth(13)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(
    URL(fileURLWithPath: outPath) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
EOF

# iconutil's iconset convention: icon_<points>x<points>[@2x].png, where @2x
# files carry 2× pixels for their point size.
render() {  # points pixels name
  swift "${TMP}/render.swift" "${ICONSET}/$3" "$2"
}

render 16   16   icon_16x16.png
render 16   32   icon_16x16@2x.png
render 32   32   icon_32x32.png
render 32   64   icon_32x32@2x.png
render 128  128  icon_128x128.png
render 128  256  icon_128x128@2x.png
render 256  256  icon_256x256.png
render 256  512  icon_256x256@2x.png
render 512  512  icon_512x512.png
render 512  1024 icon_512x512@2x.png

mkdir -p "$(dirname "${OUT}")"
iconutil -c icns "${ICONSET}" -o "${OUT}"
echo "Wrote ${OUT}"
