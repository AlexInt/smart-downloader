import XCTest
@testable import SwiftDownloadCore

final class DownloadLayoutTests: XCTestCase {
    private let root = URL(fileURLWithPath: "/tmp/root", isDirectory: true)

    func testMacFlatEpisodeLayout() {
        let task = SDDownloadTask(url: "https://x.test/a.m3u8", title: "第01集",
                                  seriesName: "有五个姐姐的我 第二季", episodeSort: 1)
        XCTAssertEqual(SDDownloadLayout.macFlat.parentDirectory(task, root).path,
                       "/tmp/root/有五个姐姐的我/S02")
        XCTAssertEqual(SDDownloadLayout.macFlat.folderBase(task), "有五个姐姐的我_s02ep01")
    }

    func testMacFlatLooseLayout() {
        let task = SDDownloadTask(url: "https://x.test/a.m3u8", title: "散装视频")
        XCTAssertEqual(SDDownloadLayout.macFlat.parentDirectory(task, root).path, "/tmp/root")
        XCTAssertEqual(SDDownloadLayout.macFlat.folderBase(task), "散装视频")
    }

    func testCustomLayoutKeepsPlatformFolders() {
        // iOS 布局：剧名目录 + 第NN集
        let layout = SDDownloadLayout(
            parentDirectory: { task, root in
                guard let series = task.seriesName else { return root }
                return root.appendingPathComponent(series, isDirectory: true)
            },
            folderBase: { $0.title })
        let task = SDDownloadTask(url: "https://x.test/a.m3u8", title: "第03集",
                                  seriesName: "测试剧", episodeSort: 3)
        XCTAssertEqual(layout.parentDirectory(task, root).path, "/tmp/root/测试剧")
        XCTAssertEqual(layout.folderBase(task), "第03集")
    }
}
