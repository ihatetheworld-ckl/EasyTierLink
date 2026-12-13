#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"
APP="${APP_OUT:-/Applications/EasyTierLink.app}"

rm -rf "$BUILD" "$APP"
mkdir -p "$BUILD/EasyTierLink.iconset" "$APP/Contents/MacOS" "$APP/Contents/Resources/bridge"

# Generate refined obsidian squircle app icon with twin-node link glyph
swift - "$BUILD/EasyTierLink.iconset" <<'SWIFT'
import AppKit

let outDir = CommandLine.arguments[1]
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

for (px, name) in sizes {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Deep obsidian graphite squircle background
    let rect = NSRect(x: s * 0.08, y: s * 0.08, width: s * 0.84, height: s * 0.84)
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: s * 0.21, yRadius: s * 0.21)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.16, green: 0.19, blue: 0.26, alpha: 1.0),
        NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.13, alpha: 1.0)
    ])!
    grad.draw(in: bgPath, angle: -65)

    // Subtle specular rim & inner border
    NSColor.white.withAlphaComponent(0.18).setStroke()
    bgPath.lineWidth = max(1.0, s * 0.015)
    bgPath.stroke()

    let sheen = NSBezierPath(
        roundedRect: NSRect(x: s * 0.12, y: s * 0.54, width: s * 0.76, height: s * 0.34),
        xRadius: s * 0.16, yRadius: s * 0.16
    )
    NSColor.white.withAlphaComponent(0.08).setFill()
    sheen.fill()

    // Twin-node direct link mark
    let leftNode = NSBezierPath(ovalIn: NSRect(x: s * 0.23, y: s * 0.41, width: s * 0.18, height: s * 0.18))
    NSColor(calibratedRed: 0.38, green: 0.65, blue: 0.98, alpha: 1.0).setFill()
    leftNode.fill()

    let rightNode = NSBezierPath(ovalIn: NSRect(x: s * 0.59, y: s * 0.41, width: s * 0.18, height: s * 0.18))
    NSColor(calibratedRed: 0.20, green: 0.83, blue: 0.60, alpha: 1.0).setFill()
    rightNode.fill()

    let linkLine = NSBezierPath()
    linkLine.move(to: NSPoint(x: s * 0.41, y: s * 0.50))
    linkLine.line(to: NSPoint(x: s * 0.59, y: s * 0.50))
    linkLine.lineWidth = max(1.5, s * 0.065)
    linkLine.lineCapStyle = .round
    NSColor.white.withAlphaComponent(0.92).setStroke()
    linkLine.stroke()

    let chevron = NSBezierPath()
    chevron.move(to: NSPoint(x: s * 0.53, y: s * 0.60))
    chevron.line(to: NSPoint(x: s * 0.62, y: s * 0.50))
    chevron.line(to: NSPoint(x: s * 0.53, y: s * 0.40))
    chevron.lineWidth = max(1.5, s * 0.055)
    chevron.lineCapStyle = .round
    chevron.lineJoinStyle = .round
    NSColor.white.withAlphaComponent(0.88).setStroke()
    chevron.stroke()

    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}
SWIFT

iconutil -c icns "$BUILD/EasyTierLink.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>EasyTierLink</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.ckl.EasyTierLink</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>EasyTierLink</string>
    <key>CFBundleDisplayName</key>
    <string>EasyTierLink</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.1</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

swiftc -O \
    -target arm64-apple-macosx26.0 \
    -parse-as-library \
    "$ROOT/Sources/"*.swift \
    -framework SwiftUI \
    -framework AppKit \
    -o "$APP/Contents/MacOS/EasyTierLink"

cp "$ROOT/bridge/etlink.py" "$ROOT/bridge/easytierlink_mcp.py" "$APP/Contents/Resources/bridge/"
chmod +x "$APP/Contents/Resources/bridge/etlink.py" "$APP/Contents/Resources/bridge/easytierlink_mcp.py"

SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
echo "Built $APP successfully."
