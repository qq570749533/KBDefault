TARGET = iphone:clang:16.5:15.0
ARCHS = arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KBProbe

KBProbe_FILES = KBProbe.m
KBProbe_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-variable
KBProbe_LDFLAGS = -Wl,-x

include $(THEOS_MAKE_PATH)/tweak.mk
