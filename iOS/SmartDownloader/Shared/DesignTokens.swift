import SwiftUI
import UIKit

// MARK: - Hex 颜色

extension Color {
    /// 设计稿色值以 #RRGGBB 记录，便于与画布逐项核对。
    init(hex: String) {
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: raw).scanHexInt64(&value)
        self.init(
            red:   Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue:  Double(value & 0xFF) / 255
        )
    }
}

// MARK: - Design Tokens · DramaWave 中文版（紫）

enum DWColor {
    // 基础
    static let background   = Color(hex: "#0A0A0F")
    static let surface      = Color(hex: "#16161F")
    static let primary      = Color(hex: "#FF5A5F")
    static let gold         = Color(hex: "#F5C451")

    // 文字
    static let textPrimary  = Color.white
    static let textBody     = Color(hex: "#E2E2E8")
    static let textMuted    = Color(hex: "#C9C9D2")
    static let textHint     = Color(hex: "#9A9AA5")
    static let textTime     = Color(hex: "#B5B5BE")
    static let textSwipe    = Color(hex: "#C9B98A")

    // 紫色版画面（VideoBg 三色标，top → bottom）
    static let videoTop     = Color(hex: "#16101F")
    static let videoMid     = Color(hex: "#2E1530")
    static let videoBottom  = background

    // 中央打光（SceneGlow 径向两色标）
    static let glowCenter   = Color(hex: "#F28C73")
    static let glowEdge     = Color(hex: "#994073")

    // 头像渐变
    static let avatarTop    = Color(hex: "#7C3AED")
    static let avatarBottom = Color(hex: "#DB2777")

    // 剧集详情页（drama-detail.html，390×840）专用色，屏内取值与播放页同一套设计系统
    static let posterTop       = Color(hex: "#2A1240")
    static let posterMid       = Color(hex: "#6B2154")
    static let posterBottom    = Color(hex: "#100A1A")
    static let ctaEnd          = Color(hex: "#FF8A5B")
    static let coverPlaceholder = Color(hex: "#1A1A22")
    static let placeholderIcon = Color(hex: "#5A5A68")
    static let tagFill         = Color.white.opacity(0.16)
    static let divider         = Color.white.opacity(0.08)
}

// MARK: - Design Tokens · 纸本轨（「我的」页，画布 19:63 / 24:43）
//
// 与墨本轨（详情页/播放页的深底）并行的第二套视觉：「我的」页是域级浅色页，
// 色值全部来自画布节点实读，勿凭目测调整。

// MARK: - 纸本轨动态色（2026-11-21 深浅模式）
//
// 纸本页从「写死浅色」改为浅/深成对：跟随系统外观，App 层的
// `.preferredColorScheme(AppearanceStore.mode.colorScheme)` 提供一个用户覆盖。
// 规则：**纸本 token 必须成对**，以后新加纸本色也要给 dark 值；
// 墨本轨（overlay*/rate*/episode*）与播放页不参与，始终是深色。
private func dwDynamic(light: String, dark: String) -> Color {
    Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
    })
}

extension DWColor {
    /// 宣纸底
    static let paper = dwDynamic(light: "#F2F0EA", dark: "#14171A")
    /// 墨字（标题/选中态）
    static let paperInk = dwDynamic(light: "#1C1E1F", dark: "#EDEAE2")
    /// 次级墨（未选中 tab / 进度文案）
    static let paperInkSub = dwDynamic(light: "#8C9190", dark: "#9BA0A1")
    /// 图标与辅助操作文字（夜间/设置/筛选/编辑）
    static let paperIcon = dwDynamic(light: "#5A5F60", dark: "#B3B8B8")
    /// 朱砂（选中短线 / 选中胶囊态语义色）
    static let paperCinnabar = dwDynamic(light: "#A05243", dark: "#C46F5D")
    /// 剧集更新提示金（纸本上比朱砂更醒目；不要与失败红混用）
    static let paperGold = dwDynamic(light: "#B8892F", dark: "#D3A64B")
    /// 胶囊选中底
    static let paperChipSel = dwDynamic(light: "#E2DED5", dark: "#2A2E30")
    /// 胶囊未选底
    static let paperChipIdle = dwDynamic(light: "#EAE7DF", dark: "#1E2224")
    /// 纸本轨栏底顶部的发丝分隔线（与白底网页交界处才不会糊成一片）
    static let paperHairline = dwDynamic(light: "#E0DBD1", dark: "#2A2E2F")
    /// 导航栏下方分隔线（画布 24:67，比组间细线深一档）
    static let paperDivider = dwDynamic(light: "#DDD9D0", dark: "#2C3031")
    /// 分组之间的细线（画布 30:11 / 30:19）
    static let paperRule = dwDynamic(light: "#E4E0D6", dark: "#262A2B")
    /// 最弱的一档线：行尾箭头（30:9）、未选圆圈、页脚版本号（30:37）
    static let paperLineIdle = dwDynamic(light: "#B9BCB9", dark: "#4C5253")
    /// 开关关闭态轨道（画布 30:16）；开启态复用朱砂 `paperCinnabar`
    static let paperSwitchOff = dwDynamic(light: "#C9CCC9", dark: "#3B4142")
    /// 开关钮 / 勾选反白（画布 30:17）
    static let paperKnob = dwDynamic(light: "#F7F5F0", dark: "#EDEAE2")

    // 浏览页 / 下载页（画布 22:284 / 2:2）新增的四档
    /// 输入框与站点胶囊底（22:297 / 22:305，比纸底深一档的"纸面凹槽"）
    static let paperField = dwDynamic(light: "#E7E4DE", dark: "#1F2325")
    /// 输入框与站点胶囊描边（22:297 stroke #C2BFB8；画布给 0.8/0.9 不透明度，用时再压）
    static let paperFieldLine = dwDynamic(light: "#C2BFB8", dark: "#3A4041")
    /// 网页内容区兜底底色（22:321，比纸底深一档）
    static let paperCanvas = dwDynamic(light: "#EDEAE2", dark: "#1A1E20")
    /// 海报悬停：比普通纸底更明确，不和朱砂、更新金色混用。
    static let posterHover = dwDynamic(light: "#E3DFD5", dark: "#2B3034")
    static let posterHoverLine = dwDynamic(light: "#B9B3A8", dark: "#626B70")
    /// 进度轨道 / 分段下的细线（2:37 / 2:45 / 19:303）
    static let paperTrack = dwDynamic(light: "#C4C7C3", dark: "#3A4041")
    /// 进度条已下载部分（2:46，比 shell 更沉的墨）
    static let paperTrackFill = dwDynamic(light: "#35393B", dark: "#E8E6DF")
    /// 最弱一档说明文字（22:326 占位说明 / 前进禁用态 22:331）
    static let paperFaint = dwDynamic(light: "#A2A6AD", dark: "#6E7476")

    // 剧集页海报占位（2026-11-14 纸本化）：纸本里没有紫色渐变可用，
    // 无封面时给一块"墨"——白剧名压在底部 scrim 上仍然立得住。
    /// 墨块渐变三档（原 posterTop/Mid/Bottom 的纸本替身）
    static let paperInkTop    = Color(hex: "#3C4042")
    static let paperInkMid    = Color(hex: "#24282A")
    static let paperInkBottom = Color(hex: "#141719")
    /// 单色墨板：封面加载中 / 加载失败 / 无 URL 时的海报底
    static let paperInkPlate  = Color(hex: "#1A1D1E")
}

// MARK: - Design Tokens · 播放器叠层（画布 2:11 竖屏 / 22:1 横屏 / 22:77 抽屉）
//
// 播放页是墨本轨：叠层文字统一用「纸白」#E8E6DF 而非纯白，与纸本轨同一色温；
// 进度已播段与当前点用朱砂 #A05243（与纸本轨同一个语义色，两轨共享）。
extension DWColor {
    /// 叠层主文字 / 图标（返回、集数、倍速、更多、材质描边）
    static let overlayInk       = Color(hex: "#E8E6DF")
    /// 叠层弱文字（右侧互动数值 23.7万 / 热评）
    static let overlayInkSub    = Color(hex: "#C4C7C3")
    /// 朱砂当前点与已播段（画布 2:129 / 2:128）
    static let overlayCinnabar  = Color(hex: "#A05243")
    /// 选集胶囊底（画布 2:130 #22262A）
    static let overlayChip      = Color(hex: "#22262A")
    /// 全集进度的未播轨道（画布 2:127，纸白满不透明——轨道本身就是一根细白线）
    static let overlayTrack     = Color(hex: "#E8E6DF")
    /// 横屏半透明圆角方钮底（画布 22:31 / 22:36：#8C9190 @ 0.42）
    static let overlayButton    = Color(hex: "#8C9190")
    /// 右侧互动衬底的渐变墨（画布 2:207：横向 #0F1212 a0 → a0.52）。
    /// 2026-11-21 从 `DramaPlayerView` 的两处裸 hex 提成 token（`DWUIColor.overlayActionScrim` 镜像）
    static let overlayActionScrim = Color(hex: "#0F1212")
    /// 倍速抽屉底（画布 22:77 #1C1E1F）
    static let ratePanel        = Color(hex: "#1C1E1F")
    /// 倍速抽屉选项文字（画布 22:79 #E8E6DF）
    static let rateText         = Color(hex: "#E8E6DF")
    /// 倍速抽屉选中项文字（画布 22:84 #F2F0EA）
    static let rateTextSelected = Color(hex: "#F2F0EA")
    /// 倍速抽屉选中行底（画布 22:83 #35393B）
    static let rateRowSelected  = Color(hex: "#35393B")
    /// 选集抽屉底（画布 22:78 #101214）
    static let episodePanel     = Color(hex: "#101214")
    /// 选集格子底（画布 22:92 #25282B）
    static let episodeCell      = Color(hex: "#25282B")
    /// 选集当前集格子底（画布 22:98 #2A2422）与描边（#A05142）
    static let episodeCellCurrent = Color(hex: "#2A2422")
    static let episodeCellStroke  = Color(hex: "#A05142")
    /// 抽屉压暗层（画布 22:75 #0B0C0E a0.28；全屏控制器镜像用 DWUIColor.drawerDim）
    static let drawerDim          = Color(hex: "#0B0C0E")
}

// MARK: - DWUIColor · UIKit 侧镜像（审查 P1-⑪ 收口，2026-11-16）
//
// UIKit 文件（全屏控制层 / 抽屉 / 控制器）不能直接引用 SwiftUI 的 DWColor，
// 此前各自写裸 hex、全屏控制层还私设了第二个 UIColor(hex:) 解析器——已经兑现为
// 真实漂移：全屏选集描边 #A04D42 vs 竖屏面板 token #A05142。收口规则：
//   ① 色值单一来源仍是本文件——DWUIColor 每个 token 都镜像某个 DWColor token
//     （同名同值），改色先改 DWColor 再同步这里，两处不同值 = 违反单源；
//   ② UIKit 代码禁止再写裸 hex，一律 `DWUIColor.<token>`；
//   ③ UIColor(hex:) 解析器全库唯一，就在下面这个 extension（全屏控制层那份
//     私设拷贝已删）。竖屏卡片迁 UIKit 时，原 `DramaPlayerView` 的 2 处裸 hex 已提成
//     `DWColor.overlayActionScrim`（2026-11-21）。

extension UIColor {
    /// 唯一的 UIColor hex 解析器（与 Color(hex:) 同口径）
    convenience init(hex: String) {
        let raw = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: raw).scanHexInt64(&value)
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255, alpha: 1)
    }
}

enum DWUIColor {
    /// 叠层主文字 / 图标（镜像 DWColor.overlayInk）
    static let overlayInk         = UIColor(hex: "#E8E6DF")
    /// 叠层弱文字（镜像 DWColor.overlayInkSub）
    static let overlayInkSub      = UIColor(hex: "#C4C7C3")
    /// 朱砂（当前点 / 已播段 / 选中态，镜像 DWColor.overlayCinnabar）
    static let overlayCinnabar    = UIColor(hex: "#A05243")
    /// 金（长按 2x 提示等叠层强调，镜像 DWColor.gold）
    static let overlayGold        = UIColor(hex: "#F5C451")
    /// 未播轨道（镜像 DWColor.overlayTrack）
    static let overlayTrack       = UIColor(hex: "#E8E6DF")
    /// 选集胶囊底（镜像 DWColor.overlayChip）
    static let overlayChip        = UIColor(hex: "#22262A")
    /// 右侧互动衬底渐变墨（镜像 DWColor.overlayActionScrim）
    static let overlayActionScrim = UIColor(hex: "#0F1212")
    /// 半透明圆角方钮底（画布 22:31 #8C9190 @0.42，镜像 DWColor.overlayButton）
    static let overlayButton      = UIColor(hex: "#8C9190")
    /// 倍速抽屉底（画布 22:77 #1C1E1F，镜像 DWColor.ratePanel）
    static let ratePanel          = UIColor(hex: "#1C1E1F")
    /// 倍速抽屉选项文字（镜像 DWColor.rateText）
    static let rateText           = UIColor(hex: "#E8E6DF")
    /// 倍速抽屉选中项文字（镜像 DWColor.rateTextSelected）
    static let rateTextSelected   = UIColor(hex: "#F2F0EA")
    /// 倍速抽屉选中行底（镜像 DWColor.rateRowSelected）
    static let rateRowSelected    = UIColor(hex: "#35393B")
    /// 选集抽屉底（画布 22:78 #101214，镜像 DWColor.episodePanel）
    static let episodePanel       = UIColor(hex: "#101214")
    /// 选集格子底（画布 22:92 #25282B，镜像 DWColor.episodeCell）
    static let episodeCell        = UIColor(hex: "#25282B")
    /// 选集当前集格子底（画布 22:98 #2A2422，镜像 DWColor.episodeCellCurrent）
    static let episodeCellCurrent = UIColor(hex: "#2A2422")
    /// 选集当前集描边（#A05142，镜像 DWColor.episodeCellStroke——
    /// 全屏侧曾是 #A04D42，与竖屏 token 漂移，P1-⑪ 已对齐）
    static let episodeCellStroke  = UIColor(hex: "#A05142")
    /// 抽屉压暗层（画布 22:75 #0B0C0E a0.28，镜像 DWColor.drawerDim）
    static let drawerDim          = UIColor(hex: "#0B0C0E")
    /// 正文（镜像 DWColor.textBody）
    static let textBody           = UIColor(hex: "#E2E2E8")
    /// 弱提示（镜像 DWColor.textHint）
    static let textHint           = UIColor(hex: "#9A9AA5")
    /// 加载渐变三段（镜像 DWColor.videoTop / videoMid / videoBottom(=background)）
    static let videoTop           = UIColor(hex: "#16101F")
    static let videoMid           = UIColor(hex: "#2E1530")
    static let videoBottom        = UIColor(hex: "#0A0A0F")
    /// 加载态暖光（镜像 DWColor.glowCenter / glowEdge）
    static let glowCenter         = UIColor(hex: "#F28C73")
    static let glowEdge           = UIColor(hex: "#994073")
}

// MARK: - Design Tokens · 底部标签栏（画布 19:225 / 22:157）
//
// 栏底跟随所在页的轨：浏览/下载页是墨本深底，栏也压墨，图标与文字转纸白；
// 「我的」页是纸本，栏同纸，选中用墨字 + 朱砂点。两轨只有这三个角色色不同，
// 几何（图标 22 / 文字 fs10 / 朱砂点 4×4）完全一致。
extension DWColor {
    /// 墨本轨：栏底（与 DownloadsView 的页面底色同一值，栏与页无缝）
    static let barInk         = background
    /// 墨本轨：选中图标 / 文字（纸白，不用纯白，与纸本轨同一色温）
    static let barInkSelected = Color(hex: "#EDEAE2")
    /// 墨本轨：未选中图标 / 文字
    static let barInkIdle     = Color(hex: "#6F7576")
}

enum DWFont {
    /// 设计稿字体：Inter（西文）/ Noto Sans SC（中文）。
    /// 把两款字体文件加入工程并在 Info.plist 注册后改为 true，即可 1:1 还原；
    /// 默认 false 使用系统字体（中文为苹方），开箱即可编译运行。
    static let useBundledFonts = false

    /// 字重对应：Regular 400 / Medium 500 / SemiBold 600 / Bold 700 / ExtraBold 800
    static func cn(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        useBundledFonts
            ? .custom("Noto Sans SC", size: size).weight(weight)
            : .system(size: size, weight: weight)
    }

    static func en(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        useBundledFonts
            ? .custom("Inter", size: size).weight(weight)
            : .system(size: size, weight: weight)
    }

    /// 纸本轨衬线字体：设计稿「我的」页标题/剧名用 Noto Serif SC（宋体气质）。
    /// 未内置字体时退回系统衬线（中文为宋体-简），与画布的衬线感一致。
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        useBundledFonts
            ? .custom("Noto Serif SC", size: size).weight(weight)
            : .system(size: size, weight: weight, design: .serif)
    }

    // MARK: - UIKit 镜像（与上面三个一一对应，竖屏播放卡片等 UIKit 岛屿用）
    //
    // 字重映射只覆盖画布用到的档位（regular / medium / semibold / bold / heavy），
    // 其余落到 .regular；字体族与 `useBundledFonts` 同一开关，改字体只改这里。

    static func uiCN(_ size: CGFloat, _ weight: Font.Weight = .regular) -> UIFont {
        useBundledFonts
            ? UIFont(name: "Noto Sans SC", size: size) ?? .systemFont(ofSize: size, weight: uiWeight(weight))
            : .systemFont(ofSize: size, weight: uiWeight(weight))
    }

    static func uiEN(_ size: CGFloat, _ weight: Font.Weight = .regular) -> UIFont {
        useBundledFonts
            ? UIFont(name: "Inter", size: size) ?? .systemFont(ofSize: size, weight: uiWeight(weight))
            : .systemFont(ofSize: size, weight: uiWeight(weight))
    }

    static func uiSerif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: uiWeight(weight))
        if useBundledFonts, let custom = UIFont(name: "Noto Serif SC", size: size) { return custom }
        guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }

    static func uiWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
    }
}

enum DWLayout {
    /// 设计画幅，仅作等比缩放基准；容器不写死此尺寸。
    static let designWidth: CGFloat = 390
    static let designHeight: CGFloat = 840
    /// 左右安全边距（「我的」/设置页，画布 19:63 / 24:43）
    static let edge: CGFloat = 20
    /// 浏览页与下载页的左右安全边距（画布 22:284 地址栏行 / 2:2 内容区都是 22）
    static let pageEdge: CGFloat = 22
}

enum DWRadius {
    static let screen: CGFloat = 46
    static let chip: CGFloat = 13
    static let subtitle: CGFloat = 8
    static let progress: CGFloat = 2
    static let avatar: CGFloat = 24
}

// MARK: - 设计稿坐标 → SwiftUI

/// 把设计稿的左上角坐标 (x, y, w, h) 精确映射为 SwiftUI 布局。
/// 所有数值均来自设计文件的节点读取结果，勿凭目测调整。
struct DesignFrame: ViewModifier {
    let x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat
    let alignment: Alignment

    func body(content: Content) -> some View {
        content
            .frame(width: w, height: h, alignment: alignment)
            .position(x: x + w / 2, y: y + h / 2)
    }
}

extension View {
    func designFrame(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                     alignment: Alignment = .center) -> some View {
        modifier(DesignFrame(x: x, y: y, w: w, h: h, alignment: alignment))
    }
}
