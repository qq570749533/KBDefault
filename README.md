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

## 系统键盘按键圆角（1.1.3）

目标：系统拼音 26 键的**每一个键帽**都裁成 11pt 圆角，大小写状态一致。

定位链条（每一步都留了兜底，不依赖单一类名）：

1. 键盘整块容器：类名链含 `InputSetHost` / `Backdrop` / `KeyboardPlatter`，或该视图在窗口
   坐标里的矩形与 `UIKeyboardFrameEndUserInfoKey` 等大；
2. 键面：容器内类名含 `Keyplane` 的视图（`UIKBKeyplaneView`），找不到就退回容器本身；
3. 键帽：键面内尺寸 18~320 × 18~100 的视图（排除 Label / ImageView / ActivityIndicator /
   ScrollView），逐个把圆角裁成 11pt。

裁的对象有两类：键视图自身图层（键帽可能由 `layer.contents` / 背景图绘制），以及与键视图
等大、带可见填充的子层（多数键帽背景是独立的背景视图）。只裁"与键等大"的层，避免误裁
内部的小装饰。键面在切大小写、换行数、切输入法时会重新布局并清掉圆角，所以对键面与键
视图的类挂 `layoutSubviews` 补回；另外 willShow / didShow / willChangeFrame 各触发一次，
didShow 后 0.35s 再补一次。

之前 1.1.0 / 1.1.2 两次没效果的原因：改的是"键盘整块容器"的顶角，而键盘背景画在内部
键面里，裁容器看不出来；需求本身其实是"按键圆角"。

## 版本

- `1.1.3`：圆角作用对象改为**每个按键**——定位键盘容器 → 键面 → 键帽，逐个裁 11pt；替换掉
  之前裁整块容器的做法。
- `1.1.2`：尝试按键盘矩形 + 稳定类名定位整块容器（对象选错，已由 1.1.3 取代）。
- `1.1.1`：回退到 1.0.5 行为——移除系统键盘圆角与 SpringBoard 注入，代码与 1.0.5 完全一致，
  仅版本号上调，便于覆盖已装上的 1.1.0。
- `1.0.5`：运行路径与构建优化。
  1) 安全输入框判定从「收起键盘那一刻」前移到「弹出键盘那一刻」并记录：弹出时输入框必为
     第一响应者，判定准确；收起时只读一个 BOOL，不再递归遍历窗口视图树——键盘收起这条
     关键动画路径上少一次整窗扫描。顺带修掉原逻辑在 resign 之后读到空值、密码框被误预置
     的问题。
  2) 编译 `-Os`，链接 `-Wl,-x`，CI 里再显式 `strip -x`，剥掉本地符号表。
     注意 dylib 体积受段对齐限制（`__TEXT` 32KB + `__DATA_CONST`/`__DATA` 各 16KB +
     `__LINKEDIT` 补零），即使全部去符号也压在 87KB 上下，Sileo 的「安装占用」变化不明显；
     能省的是运行期开销，不是页面数字。
- `1.0.3`：签名与打包规范化——dylib 改用 Apple `codesign -f -s -` 的 ad-hoc
  SHA256 签名（identifier 为 `KBDefault.dylib`，不再是 ldid 的
  `KBDefault.dylib.<hash>.unsigned` + SHA1），deb 用
  `dpkg-deb --root-owner-group` 打包，包内文件 owner 记 root:root。
  代码与 1.0.1 完全一致。
- `1.0.1`：代码与 dylib 和 1.0.0 完全一致，仅 control 的 Version 提到 1.0.1、
  Description 恢复原版文字（同版本号 Sileo 可能不覆盖安装，所以升号发布）。