#!/usr/bin/env swift

import AppKit

// MARK: - Config

// The app's accent colour, deepening toward the bottom.
let accent = color(0x5A8B4A)
let gradientDarkening: CGFloat = 0.3
let languages = ["en", "ja"]
let roundedFont = true
// Also writes iPhone 6.3/<lang>/ at 1206 × 2622 from the same captures: App Store Connect refuses 1242 × 2688 in the 6.3" slot.
let emitIPhone63 = false

func copy(_ en: (String, String), _ ja: (String, String)) -> [String: Copy] {
    ["en": Copy(header: en.0, caption: en.1), "ja": Copy(header: ja.0, caption: ja.1)]
}

let copyTable: [String: [String: Copy]] = [
    "01-browsing": copy(("Ask, and Oak browses", "Oak opens pages and fills in forms while you watch"),
                        ("頼めばOakがブラウズ", "ページを開いて入力まで、いつでも引き継げる")),
    "02-answer": copy(("Get the answer, not tabs", "Oak sums up what it found, and you can follow up"),
                      ("タブを開かず答えだけ", "わかったことをまとめて、続けて質問もできる")),
    "03-steps": copy(("See every step", "Tap Show steps to see what Oak read and did"),
                     ("すべてのステップを確認", "「ステップを表示」で読んだページや操作を確認")),
    "04-result-page": copy(("Results as a clean page", "Compare options in a table Oak puts together"),
                           ("結果を1ページにまとめる", "比較表にまとめて、見比べやすく")),
    "05-handoff": copy(("You sign in, Oak goes on", "Do passkeys and CAPTCHAs yourself, then Oak picks up"),
                       ("パスキーはあなたの番", "パスキーやCAPTCHAを終えるとOakが再開")),
    "06-confirm": copy(("Check before Oak orders", "Oak asks you to Approve or Decline a purchase"),
                       ("注文の前に確認", "購入の前に、承認か拒否かを選べる")),
    "07-skills": copy(("Teach Oak your routines", "Import skills, then type / to run one"),
                      ("よく使う手順をスキルに", "スキルを読み込んで / からすぐ実行")),
]

func shots(_ names: [String]) -> [Screenshot] {
    names.map { Screenshot(name: $0, copy: copyTable[$0]!) }
}

let allShots = ["01-browsing", "02-answer", "03-steps", "04-result-page", "05-handoff", "06-confirm", "07-skills"]
let iPhoneScreenshots = shots(allShots)
let iPadScreenshots = shots(allShots)
let macScreenshots = shots(["01-browsing", "04-result-page", "07-skills"])

// MARK: - Devices

let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let requestedDevices = Set(CommandLine.arguments.dropFirst())

enum Device: String {
    case iPhone
    case iPhone63 = "iPhone 6.3"
    case iPad
    case mac = "Mac"

    var canvasSize: NSSize {
        switch self {
        case .iPhone: NSSize(width: 1242, height: 2688)
        case .iPhone63: NSSize(width: 1206, height: 2622)
        case .iPad: NSSize(width: 2064, height: 2752)
        case .mac: NSSize(width: 2880, height: 1800)
        }
    }

    var isRequested: Bool { requestedDevices.isEmpty || requestedDevices.contains(rawValue) }

    var textStyle: TextStyle {
        switch self {
        case .iPhone, .iPhone63, .iPad:
            TextStyle(headerSize: 84 * scale, captionSize: 44 * scale, gap: 4 * scale, width: canvasSize.width - 96 * scale)
        case .mac: TextStyle(headerSize: 120, captionSize: 60, gap: 8, width: canvasSize.width - 240)
        }
    }

    // One band height for every shot of a device, so the device sits in the same place in all of them.
    func textBand(_ sets: [TextSet]) -> CGFloat {
        let inkHeight = sets.map(\.inkHeight).max() ?? 0
        return switch self {
        case .iPhone, .iPhone63: inkHeight + 2 * 88 * scale
        case .iPad: 300 * scale
        case .mac: inkHeight + 2 * 90
        }
    }

    var scale: CGFloat { canvasSize.width / Device.iPhone.canvasSize.width }

    func rawDir(_ language: String) -> URL {
        scriptDir.appendingPathComponent("Raw").appendingPathComponent(self == .iPhone63 ? Device.iPhone.rawValue : rawValue).appendingPathComponent(language)
    }

    func outDir(_ language: String) -> URL {
        scriptDir.appendingPathComponent(rawValue).appendingPathComponent(language)
    }
}

struct Copy {
    let header: String
    let caption: String
}

struct Screenshot {
    let name: String
    let copy: [String: Copy]
}

func color(_ hex: UInt32) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: 1
    )
}

let gradientTop = accent
let gradientBottom = accent.blended(withFraction: gradientDarkening, of: .black)!

// MARK: - Text

// Japanese runs get their font directly, with proportional kana; through a cascade list 、。 stay full width.
func styled(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
    let system = NSFont.systemFont(ofSize: size, weight: weight)
    let rounded = roundedFont
        ? system.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        : system
    let japaneseName = roundedFont
        ? (weight >= .semibold ? "TsukuARdGothic-Bold" : "TsukuARdGothic-Regular")
        : (weight >= .semibold ? "HiraginoSans-W7" : "HiraginoSans-W5")
    let japanese = NSFont(
        descriptor: NSFontDescriptor(name: japaneseName, size: size).addingAttributes([.featureSettings: [[
            NSFontDescriptor.FeatureKey.typeIdentifier: kTextSpacingType,
            .selectorIdentifier: kAltProportionalTextSelector,
        ]]]),
        size: size
    ) ?? rounded
    let string = NSMutableAttributedString(string: text, attributes: [.font: rounded, .foregroundColor: color])
    for (offset, character) in text.utf16.enumerated() where isJapanese(character) {
        string.addAttribute(.font, value: japanese, range: NSRange(location: offset, length: 1))
    }
    return string
}

func isJapanese(_ unit: UTF16.CodeUnit) -> Bool {
    switch unit {
    case 0x3000...0x30FF, 0x3400...0x9FFF, 0xFF00...0xFFEF: true
    default: false
    }
}

struct Line {
    let line: CTLine
    let width: CGFloat
    // Measured from the glyphs, not the font's ascent/descent, so text centres on its ink.
    let inkAbove: CGFloat
    let inkBelow: CGFloat

    init(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        line = CTLineCreateWithAttributedString(styled(text, size: size, weight: weight, color: color))
        width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        inkAbove = ink.maxY
        inkBelow = -ink.minY
    }

    static func fittingSize(_ text: String, size: CGFloat, weight: NSFont.Weight, maxWidth: CGFloat) -> CGFloat {
        var fontSize = size
        while fontSize > 10, Line(text, size: fontSize, weight: weight, color: .white).width > maxWidth {
            fontSize -= 2
        }
        return fontSize
    }

    func draw(baseline: CGFloat, canvasWidth: CGFloat) {
        let context = NSGraphicsContext.current!.cgContext
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: ((canvasWidth - width) / 2).rounded(), y: baseline)
        CTLineDraw(line, context)
    }
}

struct TextStyle {
    let headerSize: CGFloat
    let captionSize: CGFloat
    let gap: CGFloat
    let width: CGFloat
}

// Every shot of a device in one language shares one header size, one caption size and the same baselines.
struct TextSet {
    let headerSize: CGFloat
    let captionSize: CGFloat
    let baselineGap: CGFloat
    let inkAbove: CGFloat
    let inkBelow: CGFloat

    var inkHeight: CGFloat { inkAbove + baselineGap + inkBelow }

    init(_ copies: [Copy], style: TextStyle) {
        headerSize = copies.map {
            Line.fittingSize($0.header, size: style.headerSize, weight: .bold, maxWidth: style.width)
        }.min() ?? style.headerSize
        captionSize = copies.map {
            Line.fittingSize($0.caption, size: style.captionSize, weight: .medium, maxWidth: style.width)
        }.min() ?? style.captionSize
        let header = NSFont.systemFont(ofSize: headerSize, weight: .bold)
        let caption = NSFont.systemFont(ofSize: captionSize, weight: .medium)
        baselineGap = -header.descender + style.gap + caption.ascender
        let (headerSize, captionSize) = (headerSize, captionSize)
        inkAbove = copies.map { Line($0.header, size: headerSize, weight: .bold, color: .white).inkAbove }.max() ?? 0
        inkBelow = copies.map {
            Line($0.caption, size: captionSize, weight: .medium, color: .white).inkBelow
        }.max() ?? 0
    }

    func draw(_ copy: Copy, between top: CGFloat, and bottom: CGFloat, canvasWidth: CGFloat) {
        let headerBaseline = ((top + bottom + inkHeight) / 2 - inkAbove).rounded()
        Line(copy.header, size: headerSize, weight: .bold, color: .white)
            .draw(baseline: headerBaseline, canvasWidth: canvasWidth)
        Line(copy.caption, size: captionSize, weight: .medium, color: NSColor.white.withAlphaComponent(0.92))
            .draw(baseline: headerBaseline - baselineGap, canvasWidth: canvasWidth)
    }
}

// MARK: - Device frames

func cgImage(of image: NSImage) -> CGImage {
    image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
}

func drawFilled(_ raw: CGImage, in rect: CGRect, context: CGContext) {
    let rawSize = CGSize(width: raw.width, height: raw.height)
    let scale = max(rect.width / rawSize.width, rect.height / rawSize.height)
    let drawSize = CGSize(width: rawSize.width * scale, height: rawSize.height * scale)
    context.draw(raw, in: CGRect(
        x: rect.midX - drawSize.width / 2,
        y: rect.midY - drawSize.height / 2,
        width: drawSize.width,
        height: drawSize.height
    ))
}

func turnedClockwise(_ image: CGImage) -> CGImage {
    let width = image.height, height = image.width
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.translateBy(x: 0, y: CGFloat(height))
    context.rotate(by: -.pi / 2)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage()!
}

let hardwareImage = NSImage(contentsOf: scriptDir.appendingPathComponent("Hardware@2x.png"))!
let displayImage = NSImage(contentsOf: scriptDir.appendingPathComponent("Display@2x.png"))!
let hardwareCG = cgImage(of: hardwareImage)
let displayCG = cgImage(of: displayImage)
let hardwarePixel = NSSize(width: hardwareCG.width, height: hardwareCG.height)
let displayPixel = NSSize(width: displayCG.width, height: displayCG.height)
let displayOrigin = NSPoint(
    x: (hardwarePixel.width - displayPixel.width) / 2,
    y: (hardwarePixel.height - displayPixel.height) / 2
)

func framediPhone(raw: CGImage) -> NSImage {
    let image = NSImage(size: hardwarePixel)
    image.lockFocus()
    let ctx = NSGraphicsContext.current!.cgContext
    hardwareImage.draw(in: NSRect(origin: .zero, size: hardwarePixel))
    let displayRect = CGRect(origin: displayOrigin, size: displayPixel)
    ctx.saveGState()
    ctx.clip(to: displayRect, mask: displayCG)
    drawFilled(raw, in: displayRect, context: ctx)
    ctx.restoreGState()
    image.unlockFocus()
    return image
}

func withShadow(radius: CGFloat, offset: CGFloat, opacity: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.current?.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(opacity)
    shadow.shadowBlurRadius = radius
    shadow.shadowOffset = NSSize(width: 0, height: -offset)
    shadow.set()
    draw()
    NSGraphicsContext.current?.restoreGraphicsState()
}

let iPadBezel: CGFloat = 0.03
let iPadCornerRadius: CGFloat = 0.05
let iPadScreenAspect: CGFloat = 2064 / 2752

func drawiPad(raw: NSImage, in rect: NSRect) {
    let ctx = NSGraphicsContext.current!.cgContext
    let bezel = rect.width * iPadBezel
    let outerRadius = rect.width * iPadCornerRadius

    withShadow(radius: 60, offset: 24, opacity: 0.35) {
        color(0x1C1C1E).setFill()
        NSBezierPath(roundedRect: rect, xRadius: outerRadius, yRadius: outerRadius).fill()
    }

    let rim = NSBezierPath(
        roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: outerRadius - 2, yRadius: outerRadius - 2
    )
    rim.lineWidth = 4
    color(0x5A5A5E).setStroke()
    rim.stroke()

    let screenRect = rect.insetBy(dx: bezel, dy: bezel)
    let screenRadius = max(outerRadius - bezel * 0.8, 0)
    ctx.saveGState()
    NSBezierPath(roundedRect: screenRect, xRadius: screenRadius, yRadius: screenRadius).addClip()
    drawFilled(cgImage(of: raw), in: screenRect, context: ctx)
    ctx.restoreGState()
}

// MARK: - Layouts

// A landscape capture is turned upright so it shows as large as a portrait one.
func drawiPhone(copy: Copy, text: TextSet, band: CGFloat, raw: NSImage, canvasSize: NSSize) {
    let s = canvasSize.width / Device.iPhone.canvasSize.width
    let rawCG = cgImage(of: raw)
    let device = framediPhone(raw: rawCG.width > rawCG.height ? turnedClockwise(rawCG) : rawCG)
    let aspect = hardwarePixel.width / hardwarePixel.height

    let deviceTop = canvasSize.height - band
    var deviceSize = NSSize(width: (deviceTop - 88 * s) * aspect, height: deviceTop - 88 * s)
    if deviceSize.width > canvasSize.width - 120 * s {
        deviceSize.width = canvasSize.width - 120 * s
        deviceSize.height = deviceSize.width / aspect
    }
    let rect = NSRect(
        x: ((canvasSize.width - deviceSize.width) / 2).rounded(), y: (deviceTop - deviceSize.height).rounded(),
        width: deviceSize.width, height: deviceSize.height
    )
    withShadow(radius: 60, offset: 24, opacity: 0.35) { device.draw(in: rect) }
    text.draw(copy, between: canvasSize.height, and: deviceTop, canvasWidth: canvasSize.width)
}

// The iPad runs off the bottom of the canvas.
func drawiPadShot(copy: Copy, text: TextSet, band: CGFloat, raw: NSImage, canvasSize: NSSize) {
    let s = Device.iPad.scale
    let screenHeight = (1 - 2 * iPadBezel) / iPadScreenAspect
    let aspect = 1 / (screenHeight + 2 * iPadBezel)
    let deviceTop = canvasSize.height - band
    // Only the bottom bezel runs off, so UI pinned to the bottom of the screen stays in.
    let deviceWidth = min(canvasSize.width - 140 * s, (deviceTop / (1 / aspect - iPadBezel)).rounded())
    let deviceHeight = deviceWidth / aspect
    drawiPad(raw: raw, in: NSRect(
        x: ((canvasSize.width - deviceWidth) / 2).rounded(), y: (deviceTop - deviceHeight).rounded(),
        width: deviceWidth, height: deviceHeight
    ))
    text.draw(copy, between: canvasSize.height, and: deviceTop, canvasWidth: canvasSize.width)
}

// A sheet captured apart from its window: <shot>-sheet.png, with its top-left offset in points in <shot>-sheet.txt.
struct Sheet {
    let image: NSImage
    let offset: NSPoint

    init?(shot: String, in directory: URL) {
        guard let image = NSImage(contentsOf: directory.appendingPathComponent("\(shot)-sheet.png")),
              let text = try? String(contentsOf: directory.appendingPathComponent("\(shot)-sheet.txt"), encoding: .utf8)
        else { return nil }
        let numbers = text.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
        guard numbers.count == 2 else { return nil }
        self.image = image
        offset = NSPoint(x: numbers[0], y: numbers[1])
    }
}

// Text is placed against the window's frame, not its shadow, and drawn last so the shadow never covers it.
func drawMac(copy: Copy, text: TextSet, band: CGFloat, raw: NSImage, sheet: Sheet?, canvasSize: NSSize) {
    let bottomMargin: CGFloat = 100
    let windowHeight = canvasSize.height - band - bottomMargin
    let scale = windowHeight / raw.size.height
    let windowSize = NSSize(width: raw.size.width * scale, height: windowHeight)
    let windowRect = NSRect(
        x: ((canvasSize.width - windowSize.width) / 2).rounded(), y: bottomMargin,
        width: windowSize.width, height: windowSize.height
    )
    withShadow(radius: 70, offset: 30, opacity: 0.4) { raw.draw(in: windowRect) }

    if let sheet {
        let pixelScale = windowRect.width / CGFloat(cgImage(of: raw).width)
        let pointScale = windowRect.width / (CGFloat(cgImage(of: raw).width) / 2)
        let sheetCG = cgImage(of: sheet.image)
        let size = NSSize(width: CGFloat(sheetCG.width) * pixelScale, height: CGFloat(sheetCG.height) * pixelScale)
        let rect = NSRect(
            x: windowRect.minX + sheet.offset.x * pointScale,
            y: windowRect.maxY - sheet.offset.y * pointScale - size.height,
            width: size.width, height: size.height
        )
        withShadow(radius: 40, offset: 16, opacity: 0.35) { sheet.image.draw(in: rect) }
    }
    text.draw(copy, between: canvasSize.height, and: windowRect.maxY, canvasWidth: canvasSize.width)
}

// MARK: - Composition

func compose(_ shot: Screenshot, language: String, device: Device, text: TextSet, band: CGFloat) -> Bool {
    guard let copy = shot.copy[language] else { return true }
    let rawURL = device.rawDir(language).appendingPathComponent("\(shot.name).png")
    guard let raw = NSImage(contentsOf: rawURL) else {
        print("missing raw capture: \(rawURL.path)")
        return false
    }

    let canvasSize = device.canvasSize
    let image = NSImage(size: canvasSize)
    image.lockFocus()
    NSGradient(starting: gradientTop, ending: gradientBottom)?
        .draw(in: NSRect(origin: .zero, size: canvasSize), angle: -90)
    switch device {
    case .iPhone, .iPhone63: drawiPhone(copy: copy, text: text, band: band, raw: raw, canvasSize: canvasSize)
    case .iPad: drawiPadShot(copy: copy, text: text, band: band, raw: raw, canvasSize: canvasSize)
    case .mac:
        let sheet = Sheet(shot: shot.name, in: device.rawDir(language))
        drawMac(copy: copy, text: text, band: band, raw: raw, sheet: sheet, canvasSize: canvasSize)
    }
    image.unlockFocus()
    return write(image, canvasSize: canvasSize, shot: shot, language: language, device: device)
}

// Opaque RGB at exactly the canvas size: App Store Connect rejects PNGs with alpha or off-by-one sizes.
func write(_ image: NSImage, canvasSize: NSSize, shot: Screenshot, language: String, device: Device) -> Bool {
    let width = Int(canvasSize.width), height = Int(canvasSize.height)
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return false }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    image.draw(in: NSRect(origin: .zero, size: canvasSize))
    NSGraphicsContext.restoreGraphicsState()

    guard let cg = context.makeImage(),
          let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return false }
    let outDir = device.outDir(language)
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let outURL = outDir.appendingPathComponent("\(shot.name).png")
    do {
        try png.write(to: outURL)
        print("wrote \(outURL.path.replacingOccurrences(of: scriptDir.path + "/", with: ""))")
        return true
    } catch {
        print("failed to write \(outURL.path): \(error)")
        return false
    }
}

var allOK = true
var sets: [(Device, [Screenshot])] = [(.iPhone, iPhoneScreenshots), (.iPad, iPadScreenshots), (.mac, macScreenshots)]
if emitIPhone63 { sets.insert((.iPhone63, iPhoneScreenshots), at: 1) }
for (device, shots) in sets where device.isRequested && !shots.isEmpty {
    let textSets = languages.map { language in TextSet(shots.compactMap { $0.copy[language] }, style: device.textStyle) }
    let band = device.textBand(textSets)
    for (language, text) in zip(languages, textSets) {
        for shot in shots {
            allOK = compose(shot, language: language, device: device, text: text, band: band) && allOK
        }
    }
}
exit(allOK ? 0 : 1)
