#if os(macOS)
import XCTest
@testable import SwiftDownloadCore

final class MP4ExporterTests: XCTestCase {
    func testLargeErrorOutputDoesNotBlockExportQueue() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sd-export-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let playlist = root.appendingPathComponent("playlist.m3u8")
        try "#EXTM3U\n#EXTINF:1,\nseg.ts\n".write(to: playlist, atomically: true, encoding: .utf8)
        let fake = root.appendingPathComponent("fake-ffmpeg")
        try "#!/bin/sh\n/usr/bin/yes synthetic-error | /usr/bin/head -c 262144 >&2\nexit 1\n"
            .write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let finished = expectation(description: "drained stderr and returned failure")
        DispatchQueue.global(qos: .utility).async {
            defer { finished.fulfill() }
            do {
                _ = try SDMP4Exporter.export(playlist: playlist, preferredName: "test", ffmpeg: fake)
                XCTFail("fake exporter should fail")
            } catch SDMP4ExporterError.failed(let detail) {
                XCTAssertTrue(detail.contains("synthetic-error"))
                XCTAssertGreaterThan(detail.count, 200_000)
            } catch {
                XCTFail("unexpected error: \(error)")
            }
        }
        wait(for: [finished], timeout: 5)
    }
    func testRunningExporterCancelsPromptly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let playlist = root.appendingPathComponent("playlist.m3u8")
        try "#EXTM3U\n".write(to: playlist, atomically: true, encoding: .utf8)
        let fake = root.appendingPathComponent("fake-ffmpeg")
        try "#!/bin/sh\nexec /bin/sleep 30\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
        let start = Date()
        XCTAssertThrowsError(try SDMP4Exporter.export(playlist: playlist, preferredName: "test", ffmpeg: fake,
            isCancelled: { Date().timeIntervalSince(start) > 0.3 })) { error in
            XCTAssertEqual(error as? SDDownloadError, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
}
#endif
