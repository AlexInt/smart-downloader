import XCTest
@testable import SwiftDownloadCore

final class PlaylistParserTests: XCTestCase {
    func testMasterVariantSelection() {
        let text = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=1000000
        high.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=500000
        low.m3u8
        """
        XCTAssertEqual(SDPlaylistParser.bestVariantURI(in: text), "high.m3u8")
    }

    func testMediaPlaylistParsing() {
        let text = """
        #EXTM3U
        #EXT-X-MEDIA-SEQUENCE:5
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x00000000000000000000000000000005
        #EXTINF:4.0,
        seg1.ts
        #EXTINF:4.0,
        seg2.ts
        #EXT-X-ENDLIST
        """
        let base = URL(string: "https://example.com/video/playlist.m3u8")!
        let playlist = SDPlaylistParser.parse(text: text, base: base)
        XCTAssertEqual(playlist.segments.count, 2)
        XCTAssertEqual(playlist.segments[0].url.absoluteString, "https://example.com/video/seg1.ts")
        XCTAssertEqual(playlist.segments[0].iv?.count, 16)
        XCTAssertEqual(playlist.keyURLs.count, 1)
    }

    func testHexIVPadding() {
        let iv = SDPlaylistParser.parseHexIV("1")!
        XCTAssertEqual(iv.count, 16)
        XCTAssertEqual(iv.last, 1)
    }

    func testByteRangeDefaultOffset() {
        let text = """
        #EXTM3U
        #EXT-X-BYTERANGE:100@0
        #EXTINF:1,
        seg.ts
        #EXT-X-BYTERANGE:200
        #EXTINF:1,
        seg.ts
        """
        let base = URL(string: "https://example.com/p.m3u8")!
        let playlist = SDPlaylistParser.parse(text: text, base: base)
        XCTAssertEqual(playlist.segments.count, 2)
        XCTAssertEqual(playlist.segments[0].byteRange?.offset, 0)
        XCTAssertEqual(playlist.segments[1].byteRange?.offset, 100)
    }
    func testInvalidManifestDoesNotProduceSegments() {
        let base = URL(string: "https://mock.invalid/index.m3u8")!
        for text in ["not a playlist", "#EXTM3U\n#EXTINF:inf,\na.ts",
                     "#EXTM3U\n#EXTINF:1,\n#EXT-X-BYTERANGE:3@\(Int.max)\na.ts",
                     "#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:\(Int.max)\n#EXTINF:1,\na.ts\n#EXTINF:1,\nb.ts"] {
            XCTAssertTrue(SDPlaylistParser.parse(text: text, base: base).segments.isEmpty)
        }
    }

    func testRangeResponseIsValidatedAndOffsetApplied() throws {
        let url = URL(string: "https://mock.invalid/data")!
        let range = SDByteRange(length: 3, offset: 4)
        let data = Data(0..<10)
        let full = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        XCTAssertEqual(try SDURLSessionFetcher.normalizeRange(data, response: full, range: range), Data([4,5,6]))
        let partial = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: ["Content-Range":"bytes 4-6/10"])!
        XCTAssertEqual(try SDURLSessionFetcher.normalizeRange(Data([4,5,6]), response: partial, range: range), Data([4,5,6]))
        let wrong = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: ["Content-Range":"bytes 0-2/10"])!
        XCTAssertThrowsError(try SDURLSessionFetcher.normalizeRange(Data([0,1,2]), response: wrong, range: range))
    }

}
