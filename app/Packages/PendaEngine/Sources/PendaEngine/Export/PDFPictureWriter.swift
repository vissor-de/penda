import Compression
import Foundation

/// A one-page PDF holding one picture (step 4.8): the page box in points (trim, and bleed with
/// crop marks when on), the picture placed at full resolution as an image in the picture's
/// colour profile, compressed as it streams in (Flate), so a large print never sits in memory.
struct PDFPictureWriter {
    /// The page: media box size in points, the trim and bleed boxes, the picture's place and
    /// the crop marks (each a line from one point to another), all in points, y up.
    struct Page {
        var media: CGSize
        var trim: CGRect
        var bleed: CGRect?
        var picture: CGRect
        var marks: [(CGPoint, CGPoint)]
    }

    static let pointsPerMM = 72 / 25.4

    /// The page for `layout` (a print: it has a trim).
    static func page(for layout: PrintLayout) -> Page {
        let trimMM = layout.trim ?? (Double(layout.pixelWidth) / layout.dpi * 25.4, Double(layout.pixelHeight) / layout.dpi * 25.4)
        let k = pointsPerMM
        // With bleed the sheet reaches past the trim far enough for the marks, plus 1 mm.
        let slug = layout.hasBleed ? PrintLayout.markOffset + PrintLayout.markLength + 1 : 0
        let media = CGSize(width: (trimMM.width + 2 * slug) * k, height: (trimMM.height + 2 * slug) * k)
        let trim = CGRect(x: slug * k, y: slug * k, width: trimMM.width * k, height: trimMM.height * k)
        // The output's pixels start at the bleed's corner (the trim's without bleed).
        let originMM = slug - (layout.hasBleed ? PrintLayout.bleed : 0)
        let pixel = 72 / layout.dpi
        let rect = layout.pictureRect
        let pictureTop = media.height - (originMM * k + Double(rect.y) * pixel)
        let picture = CGRect(x: originMM * k + Double(rect.x) * pixel, y: pictureTop - Double(rect.height) * pixel,
                             width: Double(rect.width) * pixel, height: Double(rect.height) * pixel)
        var marks: [(CGPoint, CGPoint)] = []
        var bleed: CGRect?
        if layout.hasBleed {
            bleed = trim.insetBy(dx: -PrintLayout.bleed * k, dy: -PrintLayout.bleed * k)
            let offset = PrintLayout.markOffset * k, length = PrintLayout.markLength * k
            for x in [trim.minX, trim.maxX] {
                for y in [trim.minY, trim.maxY] {
                    let outX: CGFloat = x == trim.minX ? -1 : 1, outY: CGFloat = y == trim.minY ? -1 : 1
                    marks.append((CGPoint(x: x + outX * offset, y: y), CGPoint(x: x + outX * (offset + length), y: y)))
                    marks.append((CGPoint(x: x, y: y + outY * offset), CGPoint(x: x, y: y + outY * (offset + length))))
                }
            }
        }
        return Page(media: media, trim: trim, bleed: bleed, picture: picture, marks: marks)
    }

    private let handle: FileHandle
    private var offset = 0
    private var offsets: [Int: Int] = [:]

    private init(handle: FileHandle) { self.handle = handle }

    /// Writes the PDF to `url`: the picture `width` × `height` px of 8-bit RGB, its rows given in
    /// order by `rows` (nil once done; a throw stops it).
    static func write(to url: URL, page: Page, width: Int, height: Int, colour: ExportColour, title: String,
                      rows: () throws -> Data?) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var writer = PDFPictureWriter(handle: handle)
        try writer.body(page: page, width: width, height: height, colour: colour, title: title, rows: rows)
    }

    private static func number(_ value: Double) -> String {
        String(format: "%.3f", value).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
    }

    private static func box(_ rect: CGRect) -> String {
        "[\(number(rect.minX)) \(number(rect.minY)) \(number(rect.maxX)) \(number(rect.maxY))]"
    }

    /// A PDF text string: printable ASCII kept, the rest as UTF-16 hex.
    private static func text(_ string: String) -> String {
        if string.allSatisfy({ $0.isASCII && !"()\\".contains($0) && ($0.asciiValue ?? 0) >= 32 }) { return "(\(string))" }
        var hex = "<FEFF"
        for unit in string.utf16 { hex += String(format: "%04X", unit) }
        return hex + ">"
    }

    private mutating func put(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += data.count
    }

    private mutating func put(_ string: String) throws { try put(Data(string.utf8)) }

    private mutating func object(_ number: Int, _ body: String) throws {
        offsets[number] = offset
        try put("\(number) 0 obj\n\(body)\nendobj\n")
    }

    private mutating func body(page: Page, width: Int, height: Int, colour: ExportColour, title: String,
                               rows: () throws -> Data?) throws {
        try put("%PDF-1.6\n")
        try put(Data([0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]))
        try object(1, "<< /Type /Catalog /Pages 2 0 R >>")
        try object(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
        var boxes = "/MediaBox [0 0 \(Self.number(page.media.width)) \(Self.number(page.media.height))] /TrimBox \(Self.box(page.trim))"
        if let bleed = page.bleed { boxes += " /BleedBox \(Self.box(bleed))" }
        try object(3, "<< /Type /Page /Parent 2 0 R \(boxes) /Resources << /XObject << /Im0 5 0 R >> >> /Contents 4 0 R >>")
        var content = "q \(Self.number(page.picture.width)) 0 0 \(Self.number(page.picture.height)) "
            + "\(Self.number(page.picture.minX)) \(Self.number(page.picture.minY)) cm /Im0 Do Q\n"
        if !page.marks.isEmpty {
            // Registration colour: black on every separation a printer makes.
            content += "q 0.25 w 0 G\n"
            for (from, to) in page.marks {
                content += "\(Self.number(from.x)) \(Self.number(from.y)) m \(Self.number(to.x)) \(Self.number(to.y)) l S\n"
            }
            content += "Q\n"
        }
        try object(4, "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream")
        let profile = colour.iccProfile
        offsets[6] = offset
        try put("6 0 obj\n<< /N 3 /Alternate /DeviceRGB /Length \(profile.count) >>\nstream\n")
        try put(profile)
        try put("\nendstream\nendobj\n")
        offsets[5] = offset
        try put("5 0 obj\n<< /Type /XObject /Subtype /Image /Width \(width) /Height \(height) /ColorSpace [/ICCBased 6 0 R] "
                + "/BitsPerComponent 8 /Interpolate false /Filter /FlateDecode /Length 7 0 R >>\nstream\n")
        let length = try deflate(rows: rows)
        try put("\nendstream\nendobj\n")
        try object(7, "\(length)")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        try object(8, "<< /Title \(Self.text(title)) /Creator (Penda) /Producer (Penda) /CreationDate (D:\(formatter.string(from: Date()))Z) >>")
        let xref = offset
        var table = "xref\n0 9\n0000000000 65535 f \n"
        for number in 1...8 { table += String(format: "%010d 00000 n \n", offsets[number] ?? 0) }
        try put(table + "trailer\n<< /Size 9 /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
    }

    /// Streams the rows through zlib (deflate with its header and Adler-32); returns the bytes written.
    private mutating func deflate(rows: () throws -> Data?) throws -> Int {
        let chunk = 1 << 20
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { destination.deallocate() }
        var stream = compression_stream(dst_ptr: destination, dst_size: chunk, src_ptr: UnsafePointer(destination), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { compression_stream_destroy(&stream) }
        var written = 2
        try put(Data([0x78, 0x9C]))
        var adler = Adler32()
        func pump(_ input: Data?, finish: Bool) throws {
            try (input ?? Data()).withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stream.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(destination)
                stream.src_size = raw.count
                repeat {
                    stream.dst_ptr = destination
                    stream.dst_size = chunk
                    let status = compression_stream_process(&stream, finish ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                    guard status != COMPRESSION_STATUS_ERROR else { throw CocoaError(.fileWriteUnknown) }
                    let produced = chunk - stream.dst_size
                    if produced > 0 {
                        try put(Data(bytes: destination, count: produced))
                        written += produced
                    }
                    if finish && status == COMPRESSION_STATUS_END { return }
                } while stream.src_size > 0 || stream.dst_size == 0 || finish
            }
        }
        while let data = try rows() {
            adler.update(data)
            try pump(data, finish: false)
        }
        try pump(nil, finish: true)
        var checksum = adler.value.bigEndian
        try put(Data(bytes: &checksum, count: 4))
        return written + 4
    }
}

/// Adler-32, as zlib wraps deflate.
struct Adler32 {
    private var a: UInt32 = 1
    private var b: UInt32 = 0

    var value: UInt32 { b << 16 | a }

    mutating func update(_ data: Data) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var index = 0
            while index < bytes.count {
                let end = min(index + 5552, bytes.count)
                while index < end {
                    a &+= UInt32(bytes[index])
                    b &+= a
                    index += 1
                }
                a %= 65521
                b %= 65521
            }
        }
    }
}
