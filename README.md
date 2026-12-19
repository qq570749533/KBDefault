# 第三方输入法优先（com.local.kbdefault）1.0.1 源码

这是线上 **1.0.1** 包 `KBDefault.dylib` 的原始源码，不是逆向重建：
`KBDefault.m` 就是当初编出那个 dylib 的文件，成品 dylib（167776 字节）的 MD5 为
`bfce88bcb220ccbb18d1f6fbc40e6a41`，与本工程对应。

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
KBDefault.m                  源码（178 行，纯 ObjC + runtime，无 Logos）
KBDefault.plist              Filter：Bundles = com.apple.UIKit
control                      1.0.1，描述为原版文字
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

- `1.2.3`：修复 dylib 在 roothide 隐根环境整体加载失败——之前硬链接标准框架
  `/Library/Frameworks/CydiaSubstrate.framework`，该路径在隐根视图不可见，`MSHookMessageEx`
  符号解析失败导致 dylib 卸载，连第三方输入法优先的通知监听都没注册。本版去掉该硬链接，挂钩
  函数运行时 `dlsym(RTLD_DEFAULT, "MSHookMessageEx")` 解析（失败再按候选路径 dlopen 兜底），
  不缺库路径；解析不到时圆角 hook 跳过，输入法优先照常工作。
- `1.2.2`：修正圆角落点——键盘层级为 `UIKeyboardLayoutStar → UIKBKeyplaneView(容器) →
  UIKBKeyView(单键)`，上一版误挂容器 `UIKBKeyplaneView`，圆角未落到按键；本版改挂单键
  `UIKBKeyView`，对键视图 layer 设连续曲线四角圆角。
- `1.2.1`：键帽圆角半径调整为 10.0pt。
- `1.2.0`：在原有输入法优先逻辑上，叠加系统键盘键帽静态圆角（参照 Hang KeyboardEffects）：
  对键视图 layer 设连续曲线四角圆角；仅静态贴角，不做点击脉冲/波浪特效，不处理整块键盘轮廓
  与候选词。半径固定 10.0pt（Hang 允许 0~24pt），真机按需在 `KDKeyCornerRadius` 常量调整。
- `1.1.6`：按用户要求回退到 1.0.5 行为，移除全部按键圆角逻辑；代码与 1.0.5 逐字节一致，
  仅版本号上调以便覆盖 1.1.5。
- `1.1.5`：按键圆角改为无 swizzle + SpringBoard 跳过，避免再次进安全模式。
- `1.1.4`：紧急回退（1.1.3 崩溃时的保命包），代码回到 1.0.5。
- `1.1.3`：按容器 → 键面 → 键帽逐层定位并裁角，因为 swizzle 时机与 SpringBoard 注入导致崩溃。
- `1.1.2`：尝试按键盘矩形 + 稳定类名定位整块容器（对象选错）。
