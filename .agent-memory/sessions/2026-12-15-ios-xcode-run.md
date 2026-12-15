---
date: 2026-12-15
session: unknown
task: 复现并恢复 iOS Xcode Run，核验真机签名
status: done
tags: [iOS, Xcode, SwiftPM, signing]
files: [HANDOFF.md]
---

# iOS Xcode Run 包解析与真机签名

## 结论先行

用 Xcode 26.6 在原窗口用模拟器复现缺包。在独立 Xcode 实例打开同一 iOS 工程后，GUI Run 成功进入「账号与同步」。已有本机个人开发签名也通过了 iPhone 17 构建、安装和启动。

## 关键决策与取舍

- 先用独立派生目录跑 `xcodebuild -resolvePackageDependencies` 和模拟器构建。两者均通过，随后在当前 GUI 复现实报。
- 依次重开 iOS 工程、移出项目专属包状态文件、移出该工程专属派生目录。原进程仍然缺包。试过显式产品关联及内部 workspace 文件引用，均已撤回。独立 Xcode 实例用原工程引用即可 Run。
- 校验现有 iOS 描述文件覆盖连接设备、匹配本机有效开发签名且未过期。仅以命令行覆盖指定 Team，没有改工程签名设置。

## 踩坑

- `workspace-state.json` 中的 `dependencies: []` 同样出现在已经解析出两个本地包的干净命令行构建。用实际 resolve 结果和 GUI scheme/构建记录判断包是否加载。
- 旧 iPhone 17 Pro 模拟器的磁盘数据不在。用同一机型及 runtime 新建临时模拟器完成验证。

## 未完成 / 下一步

现场步骤见 [HANDOFF.md §4](../../HANDOFF.md#4-仍待确认的问题真正开着的)。
