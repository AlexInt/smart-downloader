# 跨会话教训

> 只收「换个人/AI 接手也会犯」的坑。稳定后提升到 `AGENTS.md` 的「约定」或交接文档，并写明去向。
> 一条一行，不写故事。

| 日期 | 教训（怎么避免） | 触发场景 | 去向 |
| --- | --- | --- | --- |
| 2026-11-23 | CAGradientLayer 径向渐变 start/end 必须在两轴各差 0.5，否则画出实色块 | 加载态暖光变褐斑 | AGENTS「播放器约定」已记 |
| 2026-11-23 | 冒烟 fixture 不要放 /tmp（软链导致 URL 相等断言假失败），用 `iOS/smoke/out` | deduptest 2b 假失败 | 本文件 |
| 2026-11-23 | 提交信息含多行时用 `git commit -F 文件`，不要把 `\n` 塞进双引号字符串 | 提交信息出现字面 \n | 本文件 |
| 2026-11-23 | 手感类改动不能只在模拟器验：先抽阈值/判据加断言，状态机重写等真机回归 | 手势仲裁拆分 | 本文件 |
| 2026-11-23 | 当前状态只写 `HANDOFF.md`，其余文档/记忆只放指针；同一事实写两处必然漂移 | 三处各写一份待办 | AGENTS「文档单一来源」 |
| 2026-11-23 | 大删交接文档前先把内容归档到 `docs/handoff/archive-*`，删完 grep 一遍 `HANDOFF §` 死引用 | HANDOFF 收敛 259→93 行 | 本文件 |
| 2026-11-26 | 「状态单一来源」只约束**长期维护的表**（待办/已验证清单），不约束会话事实；改了代码没验证本身就是一条事实，必须写进记忆 | 拒绝写记忆被用户纠正 | AGENTS「会话记忆」已改 |
| 2026-11-30 | `swift test` 默认可能只跑新测试运行器（输出 "0 tests"）；要看 XCTest 结果用 `swift test --filter <Suite>`，别把「0 tests」当通过 | SwiftPM 测试显示 0 tests | 本文件 |
| 2026-11-30 | 站点接口响应是两层 `data`：解密后的 JSON 里 `data` 才是剧集数据；写成单层会报「接口响应缺少字段」 | 抄 Python/iOS 协议时少剥一层 | 本文件 |
| 2026-11-30 | 注释里写的「能力缺口」（如「暂无行为数据，按未播处理」）要跟着数据层落地一起收口，否则缺口变成静默 bug | C1 落库后保留期清理缺播放守卫 | 本文件 |
| 2026-11-30 | `agent-memory/scripts/new.sh` 会自动前置日期；slug 别再带日期，否则生成重复日期前缀 | Mac 文档收口时传入 2026-11-30-mac-docs-consistency | 本文件 |
| 2026-11-30 | 同一套品牌资产跨 iOS/macOS 时，合成脚本只参数化**平台形状与留白**，不要复制第二份脚本 | Mac App 补 AppIcon | 本文件 |
| 2026-11-30 | 沙箱内 `swift`/`xcodebuild` 需要 `CLANG_MODULE_CACHE_PATH` / `SWIFT_MODULECACHE_PATH` 指到 /tmp，并对工作区外缓存放行，否则报 "unable to load standard library" | Mac App 图标构建 | 本文件 |
| 2026-12-02 | 用「亮像素占比」判画面形状会反噬：满屏控件占比 0.8%、中心一个字形 2.4%，面积阈值区分不了；形判断要落在包围盒+投影峰数这类几何特征上 | 抓帧判「两条竖线」 | 本文件 |
| 2026-12-12 | 本地 Swift 包在 Xcode 工程里要三处齐全：`PBXFileReference`(folder，放进 Packages 组) + `packageReferences` 里的 `XCLocalSwiftPackageReference` + 产物依赖只写 `productName`（**不要**加 `package =`，Mac 工程与 XcodeGen 都不写） | iOS 接共享包后 Xcode 一直报 Missing package product | 本文件 |
| 2026-12-12 | 不要对**默认 DerivedData** 跑 `xcodebuild -resolvePackageDependencies`：它会重写 Xcode GUI 的 `SourcePackages/workspace-state.json`，本地包会被写成空/残缺，GUI 随后报 Missing package product；命令行验证一律带 `-derivedDataPath` | 排查 GUI 包错误时自己把 GUI 状态搞坏了 | 本文件 |
| 2026-12-12 | 命令行构建成功不能证明 Xcode GUI 能构建：GUI 读的是 DerivedData 里的包状态，CLI 每次现解析；判断工程文件写法对不对，要拿同机上一个 GUI 能构建的工程（或 XcodeGen 产物）做对照 | 两次误判「已修好」 | 本文件 |
| 2026-12-12 | 同步阻塞的共享 Service 接进异步 UI 层：适配器先选队列并约定回调线程，再检查核心可变状态会不会被并发踩（token 这类实例变量要改成局部值或加锁） | iOS 接 `SDDramaSession` | 本文件 |
