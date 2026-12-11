import AppKit
import SwiftUI
import SwiftDownloadCore

/// Mac 已下载列表面板（B5）：扫描下载目录，两级结构 + 散装 + 单文件，支持删除。
/// 纸本视觉与顶栏同一套 token。列表实时性：打开时刷新 + 下载状态变化时刷新。
struct DownloadsPanel: View {
    @State private var items: [SDLibraryItem] = []
    @State private var pendingDelete: SDLibraryItem?
    @State private var expandedSeries: Set<String> = []
    var onClose: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("已下载")
                    .font(PaperFont.serif(16))
                    .foregroundStyle(PaperColor.paperInk)
                Spacer()
                Button {
                    onClose()
                } label: {
                    PaperCloseShape()
                        .stroke(PaperColor.paperIcon, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("关闭 (Esc)")
                Button {
                    refresh()
                } label: {
                    PaperReloadShape()
                        .fill(PaperColor.paperIcon)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help("刷新")
            }
            .padding(.horizontal, 22)
            .frame(height: 46)

            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)

            if items.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Text("还没有已下载的视频")
                        .font(PaperFont.cn(13))
                        .foregroundStyle(PaperColor.paperFaint)
                    Text("在网页播放器里点「下载视频」后，这里会列出已完成的条目")
                        .font(PaperFont.cn(11))
                        .foregroundStyle(PaperColor.paperFaint)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(seriesNames, id: \.self) { series in
                            seriesHeader(series)
                            if expandedSeries.contains(series) {
                                ForEach(items.filter { $0.seriesName == series }) { item in
                                    row(item, indent: true)
                                }
                            }
                        }
                        ForEach(standalone) { item in
                            row(item, indent: false)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .background(PaperColor.paper)
        .frame(width: 340)
        .onAppear { refresh() }
        .confirmationDialog("删除「\(pendingDelete?.title ?? "")」？",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let item = pendingDelete { SDLibrary.delete(item: item) }
                pendingDelete = nil
                refresh()
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
    }

    private var seriesNames: [String] {
        let names = Set(items.compactMap(\.seriesName))
        return names.sorted()
    }

    private var standalone: [SDLibraryItem] {
        items.filter { $0.seriesName == nil }
    }

    private func seriesHeader(_ series: String) -> some View {
        let eps = items.filter { $0.seriesName == series }
        let expanded = expandedSeries.contains(series)
        return HStack(spacing: 6) {
            PaperChevronShape(pointsLeft: !expanded)
                .stroke(PaperColor.paperIcon, lineWidth: 1.2)
                .frame(width: 6.5, height: 13)
            Text(series)
                .font(PaperFont.cn(13))
                .foregroundStyle(PaperColor.paperInk)
            Text("\(eps.count) 集")
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperFaint)
            Spacer()
        }
        .padding(.horizontal, 22)
        .frame(height: 34)
        .contentShape(Rectangle())
        .onTapGesture {
            if expanded { expandedSeries.remove(series) } else { expandedSeries.insert(series) }
        }
    }

    private func row(_ item: SDLibraryItem, indent: Bool) -> some View {
        HStack(spacing: 8) {
            Text(item.title)
                .font(PaperFont.cn(12))
                .foregroundStyle(PaperColor.paperInk)
                .lineLimit(1)
            Spacer()
            if let size = item.sizeBytes, size > 0 {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(PaperFont.cn(10))
                    .foregroundStyle(PaperColor.paperFaint)
            }
            Button {
                reveal(item)
            } label: {
                Text("打开")
                    .font(PaperFont.cn(10))
                    .foregroundStyle(PaperColor.paperCinnabar)
            }
            .buttonStyle(.plain)
            .help("在 Finder 中显示")
            Button {
                pendingDelete = item
            } label: {
                Text("删除")
                    .font(PaperFont.cn(10))
                    .foregroundStyle(PaperColor.paperCinnabar)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.leading, indent ? 14 : 0)
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture { reveal(item) }
    }

    /// 在 Finder 中显示：HLS 目录显示 playlist.m3u8（强调产物本体），单文件显示文件本身。
    private func reveal(_ item: SDLibraryItem) {
        let target = item.kind == .hlsFolder
            ? item.url.appendingPathComponent("playlist.m3u8")
            : item.url
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: target.path)
        if exists {
            NSWorkspace.shared.activateFileViewerSelecting([target])
            print("MAC_DBG [Library] reveal \(target.path)")
        } else {
            NSWorkspace.shared.open(item.url)
            print("MAC_DBG [Library] reveal(fallback open dir) \(item.url.path)")
        }
    }

    private func refresh() {
        items = SDLibrary.scan()
        // 默认展开所有剧（列表短时更直观）
        expandedSeries = Set(items.compactMap(\.seriesName))
    }
}
