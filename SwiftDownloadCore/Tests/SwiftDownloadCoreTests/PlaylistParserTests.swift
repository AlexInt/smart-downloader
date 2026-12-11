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
}
