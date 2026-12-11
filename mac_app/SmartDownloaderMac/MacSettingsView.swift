import SwiftUI
import SwiftDownloadCore

// MARK: - Mac「设置」页（2026-12-11 用户拍板侧边栏时点「设置」没反应 → 补页面）
//
// 与 iOS 设置页同口径，但只落 Mac 真正有的能力（不编造 iOS 专属项）：
//   下载管理：未播放视频保留期（DownloadPreferences.retentionDays）
//   关于：版本、下载目录、日志位置、恢复默认
// 纸本视觉与其它页同一套 token。

struct MacSettingsView: View {
    @State private var retentionDays: Int = DownloadPreferences.retentionDays
    @State private var showsRetentionPicker = false
    /// 「打开 Web 剧集页」：关 = 点剧集链接推原生剧集页（默认），开 = 留在网页里
    /// （与 iOS 设置页同口径，架构评审 ④「浏览页路由一个策略」的开关侧）
    @State private var useWebDramaPage = MacDramaRoutePreferences.useWebDramaPage

    private static let retentionOptions = [0, 7, 15, 30, 90]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    group("浏览") {
                        toggleRow("打开 Web 剧集页", isOn: $useWebDramaPage) {
                            MacDramaRoutePreferences.useWebDramaPage = useWebDramaPage
                            print("MAC_DBG [Settings] useWebDramaPage=\(useWebDramaPage)")
                        }
                        footnote("默认关闭：浏览页点到剧集会推入原生剧集页（可下载选集）。开启后剧集链接留在网页里打开。")
                    }

                    group("下载管理") {
                        row("未播放视频保留期", value: retentionLabel) {
                            showsRetentionPicker = true
                        }
                        footnote("启动时自动清理超期且从未播放的已下载集；选「关闭」则保留全部。")
                    }

                    group("关于") {
                        infoRow("版本", value: versionString)
                        infoRow("下载目录", value: SDDownloadEngine.downloadsDir().path)
                        infoRow("调试日志", value: MacDebugLogMirror.fileURL?.path ?? "未开启（Release）")
                        Button {
                            restoreDefaults()
                        } label: {
                            Text("恢复默认")
                                .font(PaperFont.cn(12))
                                .foregroundStyle(PaperColor.paperCinnabar)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
        }
        .background(PaperColor.paper)
        .onAppear { retentionDays = DownloadPreferences.retentionDays }
        .paperModal(isPresented: $showsRetentionPicker) {
            retentionPicker
                .frame(width: 300, height: 320)
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack {
            Text("设置")
                .font(PaperFont.serif(17))
                .foregroundStyle(PaperColor.paperInk)
            Spacer()
        }
        .padding(.horizontal, 22)
        .frame(height: 52)
    }

    // MARK: - 分组

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(PaperFont.cn(12, .semibold))
                .foregroundStyle(PaperColor.paperInkSub)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(PaperColor.paperField.opacity(0.5))
            )
        }
    }

    private func row(_ title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Text(title)
                    .font(PaperFont.cn(13))
                    .foregroundStyle(PaperColor.paperInk)
                Spacer(minLength: 8)
                Text(value)
                    .font(PaperFont.cn(12))
                    .foregroundStyle(PaperColor.paperInkSub)
                PaperChevronShape(pointsLeft: false)
                    .stroke(PaperColor.paperLineIdle, lineWidth: 1.2)
                    .frame(width: 6, height: 12)
                    .padding(.leading, 6)
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 自绘开关（纸本风：墨色轨道 + 纸白圆钮；开=朱砂底）
    private func toggleRow(_ title: String, isOn: Binding<Bool>, onChange: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(PaperFont.cn(13))
                .foregroundStyle(PaperColor.paperInk)
            Spacer(minLength: 8)
            Button {
                isOn.wrappedValue.toggle()
                onChange()
            } label: {
                ZStack(alignment: isOn.wrappedValue ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn.wrappedValue ? PaperColor.paperCinnabar : PaperColor.paperSwitchOff)
                        .frame(width: 40, height: 22)
                    Circle()
                        .fill(PaperColor.paperKnob)
                        .frame(width: 18, height: 18)
                        .padding(.horizontal, 2)
                }
                .frame(width: 40, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isOn.wrappedValue ? "已开启" : "已关闭")
        }
        .frame(height: 30)
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(PaperFont.cn(13))
                .foregroundStyle(PaperColor.paperInk)
            Spacer(minLength: 8)
            Text(value)
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperFaint)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .frame(height: 26)
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(PaperFont.cn(10))
            .foregroundStyle(PaperColor.paperFaint)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 保留期选择

    private var retentionPicker: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("未播放视频保留期")
                    .font(PaperFont.serif(15))
                    .foregroundStyle(PaperColor.paperInk)
                Spacer()
                Button { showsRetentionPicker = false } label: {
                    PaperCloseShape()
                        .stroke(PaperColor.paperIcon, lineWidth: 1.4)
                        .frame(width: 13, height: 13)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .frame(height: 44)

            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)

            VStack(spacing: 0) {
                ForEach(Self.retentionOptions, id: \.self) { days in
                    Button {
                        retentionDays = days
                        DownloadPreferences.retentionDays = days
                        showsRetentionPicker = false
                        print("MAC_DBG [Settings] retentionDays=\(days)")
                    } label: {
                        HStack {
                            Text(label(for: days))
                                .font(PaperFont.cn(13))
                                .foregroundStyle(PaperColor.paperInk)
                            Spacer()
                            if days == retentionDays {
                                PaperCheckShape()
                                    .stroke(PaperColor.paperCinnabar, lineWidth: 1.4)
                                    .frame(width: 12, height: 12)
                            }
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)

            Spacer(minLength: 0)
        }
        .background(PaperColor.paper)
    }

    private func label(for days: Int) -> String {
        days == 0 ? "关闭" : "\(days) 天"
    }

    private var retentionLabel: String {
        label(for: retentionDays)
    }

    private var versionString: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func restoreDefaults() {
        DownloadPreferences.retentionDays = 15
        retentionDays = 15
        print("MAC_DBG [Settings] restoreDefaults")
    }
}
