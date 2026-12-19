import Foundation
import VisionStageCore

/// An LED wall's pixel map (card D1-02): an image at the wall's native resolution with every
/// cabinet's outline and its number ("column.row", counted from the top left as a media server
/// maps it), for content makers and video engineers. Several walls are stacked top to bottom on
/// one canvas, in scene order.
///
/// Pure Swift (no CoreGraphics), so it renders the same on every platform and in tests.
public struct PixelMap: Sendable, Equatable {
    /// One wall on the canvas.
    public struct Wall: Sendable, Equatable {
        public var nodeID: NodeID
        public var name: String
        public var parameters: LEDWallParameters
        /// Top left on the canvas, pixels.
        public var origin: (x: Int, y: Int)
        public var width: Int
        public var height: Int

        public static func == (a: Wall, b: Wall) -> Bool {
            a.nodeID == b.nodeID && a.name == b.name && a.parameters == b.parameters && a.origin == b.origin
                && a.width == b.width && a.height == b.height
        }
    }

    public var walls: [Wall]
    public var width: Int
    public var height: Int

    /// Canvases larger than this many pixels are refused (about 256 MB of RGBA).
    public static let maxPixels = 64_000_000

    /// The walls of `nodes` (or of the whole scene) that are parametric LED walls.
    public init(document: StageDocument, nodes: [NodeID]? = nil, catalog: ProductCatalog = .bundled) {
        var walls: [Wall] = []
        var y = 0
        for id in nodes ?? document.sceneNodeIDs() {
            guard let node = document.node(id), let p = node.kind.parametric, let wall = LEDWallParameters(p, catalog: catalog) else { continue }
            let (w, h) = LEDWallLayout(wall).resolution
            guard w > 0, h > 0 else { continue }
            walls.append(Wall(nodeID: id, name: node.name, parameters: wall, origin: (0, y), width: w, height: h))
            y += h
        }
        self.walls = walls
        width = walls.map(\.width).max() ?? 0
        height = y
    }

    // MARK: Drawing

    /// Fill colours of the cabinets: a checker of two shades per hue band, the hue changing every column.
    static let palette: [(UInt8, UInt8, UInt8)] = [
        (200, 40, 40), (40, 160, 60), (40, 80, 200), (200, 160, 30), (150, 50, 180), (30, 160, 170),
    ]

    /// The cabinet's fill colour (`column` and `row` from the top left, 0-based).
    static func fill(column: Int, row: Int) -> (UInt8, UInt8, UInt8) {
        let c = palette[column % palette.count]
        if (column + row) % 2 == 0 { return c }
        return (UInt8(Int(c.0) * 6 / 10), UInt8(Int(c.1) * 6 / 10), UInt8(Int(c.2) * 6 / 10))
    }

    /// The label of a cabinet ("3.2": column 3, row 2, 1-based from the top left).
    public static func label(column: Int, row: Int) -> String { "\(column + 1).\(row + 1)" }

    /// RGBA pixels, row by row from the top; the canvas outside the walls is black.
    public func rgba() -> [UInt8] {
        var image = RGBAImage(width: width, height: height)
        for wall in walls {
            let p = wall.parameters
            let cw = p.cabinet.pixelsWide, ch = p.cabinet.pixelsHigh
            for row in 0..<p.rows {
                for column in 0..<p.columns {
                    let x0 = wall.origin.x + column * cw, y0 = wall.origin.y + row * ch
                    let (r, g, b) = Self.fill(column: column, row: row)
                    image.fill(x: x0, y: y0, width: cw, height: ch, r: r, g: g, b: b)
                    // A one-pixel white outline (two on cabinets over 64 px) shows the cabinet edges.
                    let line = cw >= 64 && ch >= 64 ? 2 : 1
                    image.fill(x: x0, y: y0, width: cw, height: line, r: 255, g: 255, b: 255)
                    image.fill(x: x0, y: y0 + ch - line, width: cw, height: line, r: 255, g: 255, b: 255)
                    image.fill(x: x0, y: y0, width: line, height: ch, r: 255, g: 255, b: 255)
                    image.fill(x: x0 + cw - line, y: y0, width: line, height: ch, r: 255, g: 255, b: 255)
                    // The number, centred, as large as fits in about two thirds of the cabinet.
                    let text = Self.label(column: column, row: row)
                    let scale = max(1, min(cw * 2 / 3 / max(PixelFont.width(of: text), 1), ch / 3 / PixelFont.glyphHeight))
                    if PixelFont.width(of: text) * scale <= cw - 2 * line, PixelFont.glyphHeight * scale <= ch - 2 * line {
                        let tx = x0 + (cw - PixelFont.width(of: text) * scale) / 2
                        let ty = y0 + (ch - PixelFont.glyphHeight * scale) / 2
                        PixelFont.draw(text, into: &image, x: tx, y: ty, scale: scale)
                    }
                }
            }
        }
        return image.pixels
    }

    /// The pixel map as a PNG file.
    public func png() -> Data? {
        guard width > 0, height > 0 else { return nil }
        return PNGWriter.write(width: width, height: height, rgba: rgba())
    }
}

/// A simple RGBA canvas.
struct RGBAImage {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    init(width: Int, height: Int) {
        self.width = width; self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 3, to: pixels.count, by: 4) { pixels[i] = 255 }
    }

    mutating func fill(x: Int, y: Int, width w: Int, height h: Int, r: UInt8, g: UInt8, b: UInt8) {
        let x0 = max(0, x), y0 = max(0, y), x1 = min(width, x + w), y1 = min(height, y + h)
        guard x0 < x1, y0 < y1 else { return }
        pixels.withUnsafeMutableBufferPointer { p in
            for yy in y0..<y1 {
                var i = (yy * width + x0) * 4
                for _ in x0..<x1 {
                    p[i] = r; p[i + 1] = g; p[i + 2] = b; p[i + 3] = 255
                    i += 4
                }
            }
        }
    }

    func pixel(x: Int, y: Int) -> (UInt8, UInt8, UInt8) {
        let i = (y * width + x) * 4
        return (pixels[i], pixels[i + 1], pixels[i + 2])
    }
}

/// A 5 × 7 pixel font for cabinet numbers (digits, the dot, `x`, `-`).
enum PixelFont {
    static let glyphWidth = 5, glyphHeight = 7, spacing = 1

    static let glyphs: [Character: [String]] = [
        "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
        "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        "2": ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        "3": ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
        "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
        "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
        ".": ["00000", "00000", "00000", "00000", "00000", "01100", "01100"],
        "x": ["00000", "00000", "10001", "01010", "00100", "01010", "10001"],
        "-": ["00000", "00000", "00000", "11111", "00000", "00000", "00000"],
    ]

    static func width(of text: String) -> Int {
        text.isEmpty ? 0 : text.count * (glyphWidth + spacing) - spacing
    }

    static func draw(_ text: String, into image: inout RGBAImage, x: Int, y: Int, scale: Int) {
        var cx = x
        for ch in text {
            if let rows = glyphs[ch] {
                for (ry, row) in rows.enumerated() {
                    for (rx, bit) in row.enumerated() where bit == "1" {
                        image.fill(x: cx + rx * scale, y: y + ry * scale, width: scale, height: scale, r: 255, g: 255, b: 255)
                    }
                }
            }
            cx += (glyphWidth + spacing) * scale
        }
    }
}

/// A minimal PNG encoder: 8-bit RGBA, no interlacing, filter 0, zlib (DEFLATE via the system's
/// Compression framework) with its header and Adler-32 checksum.
enum PNGWriter {
    static func write(width: Int, height: Int, rgba: [UInt8]) -> Data? {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }
        // Each scanline starts with its filter type (0 = none).
        var raw = Data(capacity: (width * 4 + 1) * height)
        rgba.withUnsafeBufferPointer { p in
            for y in 0..<height {
                raw.append(0)
                raw.append(contentsOf: UnsafeBufferPointer(rebasing: p[(y * width * 4)..<((y + 1) * width * 4)]))
            }
        }
        guard let deflated = ZipWriter.deflate(raw) else { return nil }
        var zlib = Data([0x78, 0x01])
        zlib.append(deflated)
        zlib.appendBE(adler32(raw))

        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var header = Data()
        header.appendBE(UInt32(width)); header.appendBE(UInt32(height))
        header.append(contentsOf: [8, 6, 0, 0, 0])   // 8 bits, RGBA, deflate, filter 0, no interlace
        chunk("IHDR", header, into: &png)
        chunk("IDAT", zlib, into: &png)
        chunk("IEND", Data(), into: &png)
        return png
    }

    static func chunk(_ type: String, _ body: Data, into png: inout Data) {
        png.appendBE(UInt32(body.count))
        let typed = Data(type.utf8) + body
        png.append(typed)
        png.appendBE(CRC32.checksum(typed))
    }

    static func adler32(_ data: Data) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        data.withUnsafeBytes { buffer in
            var i = 0
            let bytes = buffer.bindMemory(to: UInt8.self)
            while i < bytes.count {
                // Sum in blocks so the 32-bit sums cannot overflow before the modulo.
                let end = min(i + 5552, bytes.count)
                while i < end { a += UInt32(bytes[i]); b += a; i += 1 }
                a %= 65521; b %= 65521
            }
        }
        return b << 16 | a
    }
}

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}

// MARK: - Exporter

extension InterchangeFormat {
    /// LED wall pixel maps as PNG (D1-02). Export only.
    public static let pixelMapPNG = InterchangeFormat(id: "pixel-map-png", name: "LED pixel map (PNG)", fileExtensions: ["png"])
}

/// Writes the pixel map of the LED walls in scope (``PixelMap``). Hidden walls are left out
/// unless ``ExportOptions/includeHidden``.
public struct PixelMapExporter: Exporter {
    public let catalog: ProductCatalog

    public init(catalog: ProductCatalog = .bundled) { self.catalog = catalog }

    public var formats: [InterchangeFormat] { [.pixelMapPNG] }

    public func export(_ document: StageDocument, scope: ExportScope, to url: URL, format: InterchangeFormat,
                       options: ExportOptions, progress: ProgressReporter) async throws -> ExportReport {
        try progress.checkCancellation()
        let (data, report) = try Self.exportData(document, scope: scope, fileName: url.lastPathComponent, options: options, catalog: catalog)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw InterchangeError.unreadable(fileName: url.lastPathComponent, reason: error.localizedDescription)
        }
        return report
    }

    /// The PNG's bytes and the report. Throws when there is no LED wall in scope or the canvas is too large.
    public static func exportData(_ document: StageDocument, scope: ExportScope = .document, fileName: String = "pixel-map.png",
                                  options: ExportOptions = ExportOptions(), catalog: ProductCatalog = .bundled) throws -> (Data, ExportReport) {
        var ids: [NodeID]
        switch scope {
        case .document: ids = document.sceneNodeIDs()
        case .nodes: ids = scope.sceneNodeIDs(in: document)
        }
        if !options.includeHidden {
            let visible = Set(document.visibleSceneNodeIDs())
            ids = ids.filter(visible.contains)
        }
        let map = PixelMap(document: document, nodes: ids, catalog: catalog)
        guard !map.walls.isEmpty else {
            throw InterchangeError.unsupported("There is no parametric LED wall to map in the exported scope.")
        }
        guard map.width * map.height <= PixelMap.maxPixels else {
            throw InterchangeError.unsupported("The pixel map would be \(map.width) × \(map.height) pixels, larger than this export allows.")
        }
        guard let data = map.png() else {
            throw InterchangeError.unsupported("The pixel map could not be encoded.")
        }
        var report = ExportReport(formatID: InterchangeFormat.pixelMapPNG.id, sourceName: fileName)
        report.converted("ledWall", count: map.walls.count)
        for wall in map.walls {
            report.note("“\(wall.name)”: \(wall.width) × \(wall.height) pixels, \(wall.parameters.columns) × \(wall.parameters.rows) cabinets, from y = \(wall.origin.y).")
        }
        return (data, report)
    }
}

extension FormatRegistry {
    /// Registers the LED pixel map exporter (D1-02).
    public mutating func registerPixelMapExporter(catalog: ProductCatalog = .bundled) {
        register(PixelMapExporter(catalog: catalog))
    }
}
