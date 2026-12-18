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

- `1.0.5`：体积与判定优化——编译加 `-Os`、链接 `-Wl,-x` 去掉本地符号表，
  dylib 由 86.9KB 降到约 71KB（安装占用 72KB → 约 60KB），deb 由 4.7KB 降到约 6.2KB
  （xz -9，体积差异来自签名表，安装后占用才是实际收益）。行为上只改一处：
  安全输入框判定从「收起键盘那一刻」前移到「弹出键盘那一刻」并记录，
  此时输入框必为第一响应者，密码框跳过才真的可靠（原先在 willHide 现场读常读空）。
- `1.0.3`：签名与打包规范化——dylib 改用 Apple `codesign -f -s -` 的 ad-hoc
  SHA256 签名（identifier 为 `KBDefault.dylib`，不再是 ldid 的
  `KBDefault.dylib.<hash>.unsigned` + SHA1），deb 用
  `dpkg-deb --root-owner-group` 打包，包内文件 owner 记 root:root。
  代码与 1.0.1 完全一致。
- `1.0.1`：代码与 dylib 和 1.0.0 完全一致，仅 control 的 Version 提到 1.0.1、
  Description 恢复原版文字（同版本号 Sileo 可能不覆盖安装，所以升号发布）。