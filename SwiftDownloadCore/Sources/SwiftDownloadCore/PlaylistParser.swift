import Foundation

// MARK: - m3u8 解析（纯函数，无网络）

public struct SDByteRange: Equatable, Sendable {
    public var length: Int
    public var offset: Int?
    public init(length: Int, offset: Int? = nil) {
        self.length = length
        self.offset = offset
    }
}

public struct SDSegment: Equatable, Sendable {
    public let url: URL
    public let keyURL: URL?
    public let iv: Data?
    public var byteRange: SDByteRange?
    public var duration: Double
}

public struct SDPlaylist: Sendable {
    public var segments: [SDSegment] = []
    public var keyURLs: Set<String> = []
    public var initURL: URL?
}

public enum SDPlaylistParser {
    /// 在 master 播放列表中取最高 BANDWIDTH 的子列表地址；媒体列表返回 nil
    public static func bestVariantURI(in text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
        guard hasHeader(lines) else { return nil }
        var best: (bandwidth: Int, uri: String)?
        var index = 0
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                var probe = index + 1
                while probe < lines.count {
                    let next = lines[probe].trimmingCharacters(in: .whitespaces)
                    if next.isEmpty { probe += 1; continue }
                    if next.hasPrefix("#") { break }
                    let bandwidth = Self.bandwidth(of: line)
                    if best == nil || bandwidth > best!.bandwidth {
                        best = (bandwidth, next)
                    }
                    break
                }
            }
            index += 1
        }
        return best?.uri
    }

    private static func bandwidth(of line: String) -> Int {
        guard let range = line.range(of: #"BANDWIDTH=(\d+)"#, options: .regularExpression) else { return 0 }
        return Int(line[range].dropFirst("BANDWIDTH=".count)) ?? 0
    }

    private static func hasHeader(_ lines: [String]) -> Bool {
        lines.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))) == "#EXTM3U"
    }

    public static func parse(text: String, base: URL) -> SDPlaylist {
        let lines = text.components(separatedBy: .newlines)
        guard hasHeader(lines) else { return SDPlaylist() }
        var result = SDPlaylist()
        var mediaSequence = 0
        var currentKey: URL?
        var currentIV: Data?
        var index = 0
        var pendingByteRange: SDByteRange?
        var pendingDuration: Double?
        var uriOffsets: [String: Int] = [:]

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}")))
            if line.isEmpty { continue }

            if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
                guard let parsed = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count)
                    .trimmingCharacters(in: .whitespaces)), parsed >= 0 else { return SDPlaylist() }
                mediaSequence = parsed
            } else if line.hasPrefix("#EXT-X-KEY:") {
                if line.contains("METHOD=NONE") {
                    currentKey = nil
                    currentIV = nil
                } else if let uri = quotedValue(after: "URI", in: line) {
                    currentKey = URL(string: uri, relativeTo: base)?.absoluteURL
                    currentIV = hexIV(in: line)
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                if let uri = quotedValue(after: "URI", in: line) {
                    result.initURL = URL(string: uri, relativeTo: base)?.absoluteURL
                }
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                guard let range = parseByteRange(line.dropFirst("#EXT-X-BYTERANGE:".count)) else { return SDPlaylist() }
                pendingByteRange = range
            } else if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count)
                let firstField = value.split(separator: ",").first ?? ""
                guard let duration = Double(firstField.trimmingCharacters(in: .whitespaces)),
                      duration.isFinite, duration >= 0, duration <= 86_400 else { return SDPlaylist() }
                pendingDuration = duration
            } else if line.hasPrefix("#") {
                continue
            } else {
                guard let segmentURL = URL(string: line, relativeTo: base)?.absoluteURL,
                      let scheme = segmentURL.scheme, ["https","http","file"].contains(scheme),
                      let duration = pendingDuration else { return SDPlaylist() }
                let (sequence, overflow) = mediaSequence.addingReportingOverflow(index)
                guard !overflow else { return SDPlaylist() }
                let iv = currentIV ?? sequenceIV(sequence)
                var byteRange = pendingByteRange
                if var range = byteRange {
                    let uriKey = segmentURL.absoluteString
                    let offset = range.offset ?? uriOffsets[uriKey] ?? 0
                    let (end, rangeOverflow) = offset.addingReportingOverflow(range.length)
                    guard !rangeOverflow, offset >= 0 else { return SDPlaylist() }
                    range.offset = offset
                    byteRange = range
                    uriOffsets[uriKey] = end
                }
                result.segments.append(SDSegment(url: segmentURL, keyURL: currentKey, iv: iv,
                                                 byteRange: byteRange, duration: duration))
                if let key = currentKey { result.keyURLs.insert(key.absoluteString) }
                index += 1
                pendingByteRange = nil
                pendingDuration = nil
            }
        }
        return result
    }

    public static func quotedValue(after key: String, in line: String) -> String? {
        guard let keyRange = line.range(of: key + "=\"") else { return nil }
        let rest = line[keyRange.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[rest.startIndex..<end])
    }

    public static func parseByteRange(_ raw: Substring) -> SDByteRange? {
        let parts = raw.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count <= 2, let first = parts.first,
              let length = Int(first.trimmingCharacters(in: .whitespaces)), length > 0 else { return nil }
        var offset: Int?
        if parts.count == 2 {
            guard let value = Int(parts[1].trimmingCharacters(in: .whitespaces)), value >= 0,
                  !value.addingReportingOverflow(length).overflow else { return nil }
            offset = value
        }
        return SDByteRange(length: length, offset: offset)
    }

    public static func hexIV(in line: String) -> Data? {
        guard let range = line.range(of: "IV=0x") else { return nil }
        var hex = ""
        for char in line[range.upperBound...] {
            if char.isHexDigit { hex.append(char) } else { break }
        }
        return parseHexIV(hex)
    }

    public static func parseHexIV(_ rawHex: String) -> Data? {
        var hex = rawHex.lowercased()
        guard !hex.isEmpty else { return nil }
        if hex.count % 2 == 1 { hex = "0" + hex }
        var bytes = [UInt8]()
        var cursor = hex.startIndex
        while cursor < hex.endIndex {
            let next = hex.index(cursor, offsetBy: 2)
            guard let value = UInt8(hex[cursor..<next], radix: 16) else { return nil }
            bytes.append(value)
            cursor = next
        }
        guard bytes.count <= 16 else { return nil }
        while bytes.count < 16 { bytes.insert(0, at: 0) }
        return Data(bytes)
    }

    /// 规范缺省 IV = 该切片的 media sequence number（前 8 字节 0 + 后 8 字节大端序号）
    public static func sequenceIV(_ sequence: Int) -> Data {
        var data = Data(repeating: 0, count: 8)
        let value = UInt64(max(0, sequence)).bigEndian
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        return data
    }
}
