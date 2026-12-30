import AppKit

public struct IconPair: @unchecked Sendable {
    public let small: CGImage
    public let large: CGImage
}

/// 图标缓存：所有图标的位图放在一个文件里，直接映射进内存，不用解码
public final class IconAtlas: @unchecked Sendable {
    public static let smallPx = 44   // 22 pt @2x
    public static let largePx = 104  // 52 pt @2x
    static let smallBytes = smallPx * smallPx * 4
    static let tileBytes = smallBytes + largePx * largePx * 4
    static let magic: UInt64 = 0x31_58_44_4E_49_50_50_41 // "APPINDX1"

    struct Header: Codable {
        struct Entry: Codable { var path: String; var stamp: String }
        var environment: String
        var smallPx: Int
        var largePx: Int
        var entries: [Entry]
    }

    public struct Bitmap: Sendable {
        public var path: String
        public var stamp: String
        public var bytes: Data
        public init(path: String, stamp: String, bytes: Data) { self.path = path; self.stamp = stamp; self.bytes = bytes }
    }

    private let data: NSData
    private let offset: Int
    private let header: Header
    private let index: [String: Int]
    /// 系统升级或换了图标外观后，旧缓存先照用，再在后台整体重取
    public var environment: String { header.environment }

    private init(data: NSData, offset: Int, header: Header) {
        self.data = data; self.offset = offset; self.header = header
        index = Dictionary(header.entries.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    public static func load(_ url: URL) -> IconAtlas? {
        guard let data = try? NSData(contentsOf: url, options: .alwaysMapped), data.length > 16 else { return nil }
        let magic = data.bytes.loadUnaligned(as: UInt64.self)
        let headerLength = Int(exactly: data.bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)) ?? 0
        guard magic == Self.magic, headerLength > 0, headerLength < data.length - 16,
              let header = try? JSONDecoder().decode(Header.self, from: data.subdata(with: NSRange(location: 16, length: headerLength))),
              header.smallPx == smallPx, header.largePx == largePx else { return nil }
        let offset = Self.aligned(16 + headerLength)
        guard data.length == offset + header.entries.count * tileBytes else { return nil }
        return IconAtlas(data: data, offset: offset, header: header)
    }

    private static func aligned(_ n: Int) -> Int { (n + 16383) / 16384 * 16384 }

    public func stamp(for path: String) -> String? { index[path].map { header.entries[$0].stamp } }

    public func icon(for path: String) -> IconPair? {
        guard let i = index[path] else { return nil }
        let base = offset + i * Self.tileBytes
        guard let small = image(at: base, px: Self.smallPx), let large = image(at: base + Self.smallBytes, px: Self.largePx) else { return nil }
        return IconPair(small: small, large: large)
    }

    public func bitmap(for path: String) -> Bitmap? {
        guard let i = index[path] else { return nil }
        let r = NSRange(location: offset + i * Self.tileBytes, length: Self.tileBytes)
        return Bitmap(path: path, stamp: header.entries[i].stamp, bytes: data.subdata(with: r))
    }

    private func image(at location: Int, px: Int) -> CGImage? {
        // 图片持有 atlas，映射在图片用完之前不会释放
        let provider = CGDataProvider(dataInfo: Unmanaged.passRetained(self).toOpaque(), data: data.bytes + location, size: px * px * 4) { info, _, _ in
            Unmanaged<IconAtlas>.fromOpaque(info!).release()
        }
        return provider.flatMap { Self.makeImage($0, px) }
    }

    static func makeImage(_ provider: CGDataProvider, _ px: Int) -> CGImage? {
        CGImage(width: px, height: px, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: px * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    public static func write(_ bitmaps: [Bitmap], environment: String, to url: URL) throws {
        let header = Header(environment: environment, smallPx: smallPx, largePx: largePx,
                            entries: bitmaps.map { .init(path: $0.path, stamp: $0.stamp) })
        let json = try JSONEncoder().encode(header)
        var out = Data(capacity: aligned(16 + json.count) + bitmaps.count * tileBytes)
        withUnsafeBytes(of: magic) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(json.count)) { out.append(contentsOf: $0) }
        out.append(json)
        out.append(Data(count: aligned(out.count) - out.count))
        for b in bitmaps { out.append(b.bytes) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try out.write(to: url, options: .atomic)
    }

    /// 向系统取图标并画成两种尺寸，慢，只在后台做
    public static func render(_ app: AppRecord) -> Bitmap {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        var bytes = Data(capacity: tileBytes)
        for px in [smallPx, largePx] {
            let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bitmapInfo)!
            ctx.interpolationQuality = .high
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            icon.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
            NSGraphicsContext.restoreGraphicsState()
            bytes.append(ctx.data!.assumingMemoryBound(to: UInt8.self), count: px * px * 4)
        }
        return Bitmap(path: app.path, stamp: app.stamp, bytes: bytes)
    }

    public static func icon(from bitmap: Bitmap) -> IconPair? {
        guard let a = CGDataProvider(data: bitmap.bytes.prefix(smallBytes) as CFData),
              let b = CGDataProvider(data: Data(bitmap.bytes.dropFirst(smallBytes)) as CFData),
              let small = makeImage(a, smallPx), let large = makeImage(b, largePx) else { return nil }
        return IconPair(small: small, large: large)
    }

    public static func currentEnvironment() -> String {
        let theme = UserDefaults.standard.string(forKey: "AppleIconAppearanceTheme") ?? "default"
        return ProcessInfo.processInfo.operatingSystemVersionString + "|" + theme
    }
}
