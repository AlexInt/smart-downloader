import Foundation
import AppKit

// MARK: - Mac 外观偏好（与 iOS AppearanceStore 同口径）
//
// 纸本 token（PaperColor）本身是 NSColor 动态对，跟随系统；App 内强制外观只需
// 设 NSApp.appearance（nil = 跟随系统）。读写归 Service，View 不碰 UserDefaults。

enum MacAppearanceMode: String, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"

    var id: String { rawValue }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

struct MacAppearanceStore {
    private let defaults: UserDefaults
    private static let key = "Settings.appearance"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var mode: MacAppearanceMode {
        get {
            guard let raw = defaults.string(forKey: Self.key),
                  let mode = MacAppearanceMode(rawValue: raw) else { return .system }
            return mode
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.key) }
    }

    /// 生效：App 根部启动时调用 + 设置页选完外观再调一次，都走这一个入口
    /// （NSApp.appearance 是唯一开关，别处不要直接设）。NSApp 未建好时跳过并留日志。
    func apply() {
        guard let app = NSApp else {
            print("MAC_DBG [Settings] appearance apply skipped (NSApp nil)")
            return
        }
        app.appearance = mode.nsAppearance
        print("MAC_DBG [Settings] appearance=\(mode.rawValue)")
    }
}
