import SwiftUI

// 纸本样张段（#if DEBUG，仅模拟器截图用）——从 DramaDetailView.swift 逐字搬出（纯搬移，逻辑零改动）。
// DramaDebugFlags 是模块内访问级，主文件 body 的 DEBUG 分支照常引用。

#if DEBUG
// MARK: - 纸本样张容器（仅模拟器截图用）

/// 样张专用开关。模拟器点不了、滑不了，纸本轨又必须"改一版、看一张"。
enum DramaDebugFlags {
    /// 启动即落到内容页底，用于查看档案区与「滚过海报后的顶栏」
    static var bottomAnchor: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaPreviewBottom")
    }

    /// 下拉刷新三态定帧：`-refreshPreview pull|ready|refreshing|done`。
    /// 下拉刷新靠手指，模拟器既滑不了也不好定帧，只能让页面自己停在某一态上截。
    static var refreshPreview: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-refreshPreview"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// 档案区展开定帧（`-archiveExpandedPreview`）：模拟器点不了，展开态的高度预算
    /// 只能靠启动参数直接落到目标状态来截。
    static var archiveExpandedPreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-archiveExpandedPreview")
    }

    /// 自动跑一遍下拉刷新（`-refreshAuto`）：验证「刷新 → 已更新 → 收起」整条链路
    /// 会不会自己走回来。手势本身进不了模拟器，但状态机与 VM 调用可以这样验证。
    static var refreshAuto: Bool {
        ProcessInfo.processInfo.arguments.contains("-refreshAuto")
    }

    /// 错误态定帧（`-dramaErrorPreview`）：看错误详情块与复制按钮的排布
    static var errorPreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaErrorPreview")
    }

    /// 管理面板定帧（`-dramaManagerPreview`）：模拟器点不了「管理」，直接打开面板。
    static var managerPreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaManagerPreview")
    }

    /// 配合上一条：打开面板并预选失败集（看「重试」可用态）。
    static var managerFocusFailuresPreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaManagerFocusFailures")
    }

    /// 配合上一条：预选两集已下载 + 两集失败（看删除/重试同时可用与选中样式）。
    static var managerSelectPreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaManagerSelectPreview")
    }

    /// 配合 `-dramaManagerPreview`：管理面板直接展开到 large，方便截到失败/下载中行。
    static var managerLargePreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaManagerLargePreview")
    }

    /// 失败态定帧（`-dramaFailurePreview`）：注入两条失败，看选集区常驻失败条。
    static var failurePreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaFailurePreview")
    }

    /// 更新态定帧（`-dramaUpdatePreview`）：注入「已收藏 + baseline 8 / latest 12」，
    /// 看选集格金「新」角标（不依赖真实收藏库）。
    static var updatePreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaUpdatePreview")
    }

    /// 删除确认定帧（`-dramaDeleteConfirmPreview`）：模拟器点不了「删除」，直接弹确认框。
    static var deleteConfirmPreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaDeleteConfirmPreview")
    }

    /// 取消确认定帧（`-dramaCancelConfirmPreview`）：配合 `-dramaRingPreview active`，
    /// 让第 1 集处于下载中，再直接弹取消确认。
    static var cancelConfirmPreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaCancelConfirmPreview")
    }

    /// 删除链路自测（`-dramaAutoDeletePreview`）：样张里预置的文件改名后不弹确认，
    /// 启动 1s 直接走 deleteAllDownloaded，用于模拟器验证「任务 + 目录 + 行为数据」三处删除。
    static var autoDeletePreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaAutoDeletePreview")
    }

    /// 骨架屏定帧（`-dramaSkeletonPreview`）：只保持 loading，不注入数据，
    /// 用于给首次加载骨架屏截图（模拟器没有「慢网络」可等）。
    static var skeletonPreview: Bool {
        ProcessInfo.processInfo.arguments.contains("-dramaSkeletonPreview")
    }
}

/// 启动参数 `-dramaPreview` 打开：注入固定样本后直接渲染剧集页。
/// 存在的理由——模拟器点不了、滑不了，纸本轨又必须"改一版、看一张"；
/// 没有这个入口就只能盲改。Release 不编译。
struct DramaPreviewHost: View {
    @StateObject private var vm: DramaPageViewModel

    init(manager: DownloadManager) {
        let vm = DramaPageViewModel(target: DramaTarget(site: "https://preview.local", dramaID: "9001"),
                                    manager: manager)
        if DramaDebugFlags.skeletonPreview {
            vm.holdSkeletonPreview()
        } else if DramaDebugFlags.errorPreview {
            vm.injectPreviewError()
        } else {
            vm.injectPreviewData()
            if DramaDebugFlags.failurePreview {
                vm.injectPreviewFailure()
            }
        }
        _vm = StateObject(wrappedValue: vm)
    }

    var body: some View {
        NavigationStack { DramaDetailView(vm: vm) }
    }
}
#endif
