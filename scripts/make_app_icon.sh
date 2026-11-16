#!/usr/bin/env bash
# Generate Keepers.app's icon with CoreGraphics, then pack it with iconutil.
#
# No design dependencies and no committed binaries: the script is the
# reproducible source of the .icns (the same spirit as build_swift_app.sh
# being the distribution format).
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

// Arguments: output-png-path, pixels. CoreGraphics does the drawing; every
// size renders the same geometry so all representations agree.
let args = CommandLine.arguments
let outPath = args[1]
let pixels = Int(args[2])!

let ctx = CGContext(
    data: nil, width: pixels, height: pixels,
    bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
)!

// macOS blue, slightly calmed: reads as a Photos-adjacent utility without
// pretending to be Photos.
let background = CGColor(red: 0.23, green: 0.48, blue: 0.86, alpha: 1)
ctx.setFillColor(background)
ctx.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))

let s = CGFloat(pixels)
func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) {
    ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                       cornerWidth: r, cornerHeight: r, transform: nil))
}

// The keeper's frame: a white rounded stroke around the mid area — the
// gesture of picking one photo out of many.
ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
ctx.setLineWidth(s * 0.055)
rounded(s * 0.16, s * 0.16, s * 0.68, s * 0.68, s * 0.14)
ctx.drawPath(using: .stroke)

// The kept photo: a filled white rounded rect with one quiet horizon line.
ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
rounded(s * 0.30, s * 0.30, s * 0.40, s * 0.40, s * 0.09)
ctx.fillPath()
ctx.setFillColor(background)
rounded(s * 0.34, s * 0.345, s * 0.31, s * 0.06, s * 0.02)
ctx.fillPath()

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

iconutil -c icns "${ICONSET}" -o "${OUT}"
echo "Wrote ${OUT}"
