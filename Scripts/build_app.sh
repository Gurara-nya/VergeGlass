#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="VergeGlass"
VERSION="2.0.0"
BUILD_NUMBER="6"
if [[ "$CONFIG" != "release" && "$CONFIG" != "debug" ]] || [[ "$#" -gt 2 ]] ||
    [[ -n "${2:-}" && ( "$2" != "--dmg" || "$CONFIG" != "release" ) ]]; then
    echo "Usage: $0 [release [--dmg] | debug]" >&2
    exit 2
fi
mkdir -p "$ROOT_DIR/build"
STAGE="$(mktemp -d "$ROOT_DIR/build/.package.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
BUNDLE_DIR="$STAGE/${APP_NAME}.app"
OUTPUT="$ROOT_DIR/build/${APP_NAME}.app"
CONTENTS_DIR="$BUNDLE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "==> Building ${APP_NAME} (${CONFIG})..."
cd "$ROOT_DIR"
swift build -c "$CONFIG"

BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)/${APP_NAME}"
if [[ ! -f "$BIN_PATH" ]]; then
    echo "Error: compiled binary not found at $BIN_PATH"
    exit 1
fi

echo "==> Packaging ${APP_NAME} ${VERSION}..."
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/${APP_NAME}"
chmod +x "$MACOS_DIR/${APP_NAME}"

# Use a pinned upstream release, never copy a binary or settings from a local
# Clash Verge installation. A build with a populated cache works offline.
HELPERS="$CONTENTS_DIR/Helpers"
CORE_ASSET=mihomo-darwin-arm64-go122-v1.19.35.gz
CORE_SHA256=01db91d0727da71f1b99dec4601307e4897f36b73c36c64717865ff04f824798
CACHE="$ROOT_DIR/.build/embedded"
mkdir -p "$HELPERS" "$CACHE" "$RESOURCES_DIR/Licenses/Mihomo"
if [[ "$(lipo -archs "$BIN_PATH")" != "arm64" ]]; then
    echo "This release contains the Apple Silicon build of Mihomo." >&2
    exit 1
fi
if [[ ! -f "$CACHE/$CORE_ASSET" ]] || ! echo "$CORE_SHA256  $CACHE/$CORE_ASSET" | shasum -a 256 -c - >/dev/null; then
    curl --fail --location --silent --show-error --retry 4 --retry-all-errors --connect-timeout 15 --max-time 480 \
        "https://github.com/MetaCubeX/mihomo/releases/download/v1.19.35/$CORE_ASSET" -o "$STAGE/$CORE_ASSET"
    echo "$CORE_SHA256  $STAGE/$CORE_ASSET" | shasum -a 256 -c -
    mv "$STAGE/$CORE_ASSET" "$CACHE/$CORE_ASSET"
fi
echo "$CORE_SHA256  $CACHE/$CORE_ASSET" | shasum -a 256 -c -
gzip -dc "$CACHE/$CORE_ASSET" > "$HELPERS/mihomo"
chmod 755 "$HELPERS/mihomo"
cp ThirdParty/Mihomo/{LICENSE,NOTICE.txt} "$RESOURCES_DIR/Licenses/Mihomo/"
cp .build/checkouts/Yams/LICENSE "$RESOURCES_DIR/Licenses/Yams.txt"

echo "==> Building the isolated TUN helper..."
swiftc -parse-as-library -swift-version 6 -O -target arm64-apple-macosx26.0 \
    Sources/VergeGlass/Core/{CoreClientError,RuntimeConfig,HelperProtocol,UnixSocketTransport}.swift \
    Sources/VergeGlassHelper/Daemon.swift -o "$HELPERS/VergeGlassHelper"
for tool in mihomo VergeGlassHelper; do
    codesign --force --options runtime --identifier "dev.vergeglass.app.$tool" \
        --sign "${CODESIGN_IDENTITY:--}" "$HELPERS/$tool"
done

LOGIN="$CONTENTS_DIR/Library/LoginItems/VergeGlassLogin.app"
mkdir -p "$LOGIN/Contents/MacOS"
swiftc -swift-version 6 -O -target arm64-apple-macosx26.0 \
    Sources/VergeGlassLogin/main.swift -o "$LOGIN/Contents/MacOS/VergeGlassLogin"
cat > "$LOGIN/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>dev.vergeglass.app.login</string>
    <key>CFBundleExecutable</key><string>VergeGlassLogin</string>
    <key>CFBundleName</key><string>VergeGlass Login</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSUIElement</key><true/>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
</dict></plist>
EOF
plutil -lint "$LOGIN/Contents/Info.plist"
codesign --force --options runtime --sign "${CODESIGN_IDENTITY:--}" "$LOGIN"

# Generate a clean native Liquid Glass style AppIcon.icns
ICONSET_DIR="$STAGE/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]

func renderIcon(size: Int) -> Data? {
    let cgSize = CGSize(width: size, height: size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = cgSize

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let rect = CGRect(origin: .zero, size: cgSize)
    let inset = CGFloat(size) * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = cardRect.width * 0.23
    let clipPath = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Soft glass backdrop gradient
    ctx.saveGState()
    ctx.addPath(clipPath)
    ctx.clip()

    let colors = [
        NSColor(calibratedRed: 0.08, green: 0.56, blue: 0.96, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.25, green: 0.30, blue: 0.88, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.07, green: 0.78, blue: 0.76, alpha: 1.0).cgColor
    ] as CFArray
    let space = CGColorSpaceCreateDeviceRGB()
    if let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0.0, 0.58, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
            end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
            options: []
        )
    }

    // Specular top glass highlight
    let highlightRect = CGRect(
        x: cardRect.minX,
        y: cardRect.midY,
        width: cardRect.width,
        height: cardRect.height * 0.5
    )
    if let sheen = CGGradient(
        colorsSpace: space,
        colors: [
            NSColor.white.withAlphaComponent(0.38).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            sheen,
            start: CGPoint(x: highlightRect.midX, y: highlightRect.maxY),
            end: CGPoint(x: highlightRect.midX, y: highlightRect.minY),
            options: []
        )
    }

    // Inner glass orb
    let orbSize = cardRect.width * 0.62
    let orbRect = CGRect(
        x: cardRect.midX - orbSize / 2,
        y: cardRect.midY - orbSize / 2,
        width: orbSize,
        height: orbSize
    )
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.16).cgColor)
    ctx.fillEllipse(in: orbRect)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.45).cgColor)
    ctx.setLineWidth(max(1.5, CGFloat(size) * 0.014))
    ctx.strokeEllipse(in: orbRect)

    // Crisp vector SF Symbol inside orb
    if let sym = NSImage(systemSymbolName: "network", accessibilityDescription: nil) {
        let cfg = NSImage.SymbolConfiguration(pointSize: CGFloat(size) * 0.34, weight: .medium)
            .applying(.init(paletteColors: [.white]))
        if let styled = sym.withSymbolConfiguration(cfg) {
            let symSize = CGSize(width: CGFloat(size) * 0.42, height: CGFloat(size) * 0.42)
            let symRect = CGRect(
                x: cardRect.midX - symSize.width / 2,
                y: cardRect.midY - symSize.height / 2,
                width: symSize.width,
                height: symSize.height
            )
            styled.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 0.96)
        }
    }

    ctx.restoreGState()

    // Outer specular glass rim
    ctx.addPath(clipPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.50).cgColor)
    ctx.setLineWidth(max(1.0, CGFloat(size) * 0.012))
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in specs {
    guard let png = renderIcon(size: px) else { fatalError("Could not render \(name)") }
    try png.write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}
SWIFT

iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
test -s "$RESOURCES_DIR/AppIcon.icns"

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>VergeGlass</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.vergeglass.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHumanReadableCopyright</key>
    <string>VergeGlass · Includes Mihomo under GPLv3 and Yams under MIT</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
</dict>
</plist>
EOF

plutil -lint "$CONTENTS_DIR/Info.plist"
if [[ "$CONFIG" == "release" ]]; then
    strip -S "$MACOS_DIR/$APP_NAME"
fi

echo "==> Signing and verifying application..."
codesign --force --options runtime --sign "${CODESIGN_IDENTITY:--}" "$BUNDLE_DIR"
codesign --verify --deep --strict --verbose=2 "$BUNDLE_DIR"

if [[ "${2:-}" == "--dmg" ]]; then
    ARCH="$(lipo -archs "$MACOS_DIR/$APP_NAME" | tr ' ' '-')"
    NAME="${APP_NAME}-${VERSION}-${ARCH}.dmg"
    mkdir "$STAGE/disk"
    ditto "$BUNDLE_DIR" "$STAGE/disk/$APP_NAME.app"
    ln -s /Applications "$STAGE/disk/Applications"
    cp ThirdParty/Mihomo/NOTICE.txt "$STAGE/disk/Mihomo-Source.txt"
    echo "==> Creating $NAME..."
    if diskutil image create from --help >/dev/null 2>&1; then
        diskutil image create from --volumeName "$APP_NAME" --format UDZO "$STAGE/disk" "$STAGE/$NAME"
    else
        hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE/disk" -format UDZO "$STAGE/$NAME"
    fi
    hdiutil verify "$STAGE/$NAME"
    (cd "$STAGE" && shasum -a 256 "$NAME" > "$NAME.sha256")
    mv -f "$STAGE/$NAME" "$STAGE/$NAME.sha256" "$ROOT_DIR/build/"
fi

# Publish the staged bundle only after every required packaging step succeeds.
if [[ -e "$OUTPUT" ]]; then
    mv "$OUTPUT" "$STAGE/previous.app"
fi
if ! mv "$BUNDLE_DIR" "$OUTPUT"; then
    if [[ -e "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$OUTPUT"; fi
    exit 1
fi
echo "==> Ready: $OUTPUT"
