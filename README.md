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

## 系统键盘按键圆角（1.1.5）

1.1.3 导致 SpringBoard 安全模式，原因有两处，本版都避开了：

- **不 swizzle 任何方法**。1.1.3 在 `layoutSubviews` 里现场 `method_setImplementation`，等于在布局
  进行中改方法表；现在整版没有任何方法实现替换。
- **SpringBoard 进程直接不干活**。`com.apple.UIKit` 过滤会连带注入 SpringBoard（它也加载 UIKit），
  构造函数第一行判断进程名是否为 `SpringBoard`，是就直接返回，不装观察者、不做任何遍历。

圆角实现改成"按类名找键视图"的一次性遍历：类名链里含 `Key` 且尺寸在 18~320 × 18~100 的视图
（排除 Label / ImageView / 带 `Board` 的整键盘类），对它自身图层与和它等大、带可见填充的子层
裁 11pt 圆角。只裁"与键等大"的层，不碰键内部的小装饰（字母、图标）。

触发时机：`willShow` / `didShow` / `willChangeFrame` 各遍历一次，`didShow` 后 0.35 秒再补一次；
每次遍历上限 600 个视图，避免极端情况下扫太久。窗口来源同时取 `application.windows` 和
各 scene 的 windows（键盘在 `UITextEffectsWindow`，按指针去重）。

## 版本

- `1.1.5`：按键圆角改为无 swizzle + SpringBoard 跳过，避免再次进安全模式。
- `1.1.4`：紧急回退（1.1.3 崩溃时的保命包），代码回到 1.0.5。
- `1.1.3`：按容器 → 键面 → 键帽逐层定位并裁角，因为 swizzle 时机与 SpringBoard 注入导致崩溃。
- `1.1.2`：尝试按键盘矩形 + 稳定类名定位整块容器（对象选错）。
