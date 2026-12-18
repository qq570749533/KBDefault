TARGET = iphone:clang:16.5:15.0
# 只注入系统 UIKit（arm64e），单切片即可
ARCHS = arm64e

# 想恢复原包那种 fat 双切片，把上一行换成：
# ARCHS = arm64 arm64e

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KBDefault

KBDefault_FILES = KBDefault.m
KBDefault_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/tweak.mk

after-install::
	install.exec "killall -9 SpringBoard"