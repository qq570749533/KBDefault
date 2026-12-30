# 第三方输入法优先

第三方输入法优先：键盘收起后预置第三方输入法，下次唤起直接使用（thin arm64e / RootHide）

## 基本信息

- 包名：`com.local.kbdefault`
- 当前版本：`1.0.7`
- 架构：`iphoneos-arm64e`
- 依赖：`mobilesubstrate`
- 构建：GitHub Actions，Intel 免 brew（macos-15-intel）

## 详细说明

`KBDefault.m` 为纯输入法优先逻辑的源码，纯 ObjC + runtime，无 Logos。当前版本
**1.0.5**：只在键盘收起后预置第三方输入法，不含任何按键圆角 / 容器裁角逻辑。

## 工作原理

只在“键盘收起之后”动一次性偏好，键盘显示期间完全不干预：

1. 监听 `UIKeyboardWillHideNotification`；
2. 收起时把“下一次使用的输入法”预置为第三方输入法（`setCurrentInputModeInPreference:`）；
3. 下一次唤起键盘直接以第三方键盘构建，不走“弹出后切换”，因此没有重建白帧；
4. 不接管 getter、不拦截 `advanceToNextInputMode`，地球键切换照旧；
5. 当前是密码 / 安全输入框（`isSecureTextEntry`）时不干预。

输入法查找先走轻量的 `activeInputModes`，取不到再退到 `inputModeList`；
标识与当前一致就跳过写入，避免无谓的偏好刷新。

## 目录

```
KBDefault.m                  源码（192 行，纯 ObjC + runtime，无 Logos）
KBDefault.plist              Filter：Bundles = com.apple.UIKit
control                      1.0.5，描述为原版文字
Makefile                     Theos 工程，ARCHS = arm64e
.github/workflows/build.yml  macOS runner 自动出包
```

## 编译

本地（macOS + Theos）：

```bash
export THEOS=~/theos
make package FINALPACKAGE=1
```

或者直接推 GitHub，`Actions → Build KBDefault` 跑完下载 artifact，
workflow 里已经用 `dpkg-deb -Zxz -z9` 重新压缩。

## 关于 ABI（重要）

原包里的 `KBDefault.dylib` 是 **fat 双切片**：

| 切片 | cputype | cpusubtype | 说明 |
|---|---|---|---|
| 0 | arm64 | `0x0` | 普通 arm64 |
| 1 | arm64e | `0x2` | **旧 ABI** |

旧工具链编的 arm64e 在 iOS 15+ 属于 legacy ABI，要靠 Legacy arm64e Support（oldabi）
才能注入系统进程。用本工程的 workflow 在 `macos-latest` 上编，arm64e 切片会是
**新 ABI（`cpusubtype 0x80000002`）**，装到 16.5 上不需要 oldabi 依赖，控制字段维持
`Depends: mobilesubstrate` 即可。

只有 `com.apple.UIKit` 会加载它（UIKit 在 arm64e 进程内），所以默认 `ARCHS = arm64e`
单切片就够；想恢复原来的 fat 双切片，把 Makefile 里那行换成
`ARCHS = arm64 arm64e`。

## 版本

当前 `1.0.5`：纯输入法优先，源码内不含任何按键圆角 / 容器裁角逻辑（无 swizzle、不针对 SpringBoard）。

历史上 `1.1.2`–`1.1.6` 一条按键圆角方案已废弃：逐层定位裁角因 swizzle 时机与 SpringBoard 注入导致崩溃，无 swizzle 改造仍不稳，故整体回退到 `1.0.5` 行为，后续不再恢复圆角逻辑。
