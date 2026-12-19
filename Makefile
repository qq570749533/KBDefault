TARGET = iphone:clang:16.5:15.0
# 只注入系统 UIKit（arm64e），单切片即可
ARCHS = arm64e

# 想恢复原包那种 fat 双切片，把上一行换成：
# ARCHS = arm64 arm64e

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KBDefault

KBDefault_FILES = KBDefault.m
# ARC + 允许 UIApplication.windows 这类 iOS 15 起标记 deprecated 的老 API
# （运行时依然有效，Theos 默认 -Werror 会把它当错误）
KBDefault_CFLAGS = -fobjc-arc -Os -Wno-deprecated-declarations
# 去掉本地符号表；不硬链接 substrate 框架——挂钩函数运行时 dlsym 解析（见 KBDefault.m KDMSHook）
KBDefault_LDFLAGS = -Wl,-x

include $(THEOS_MAKE_PATH)/tweak.mk

after-install::
	install.exec "killall -9 SpringBoard"