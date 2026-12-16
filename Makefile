TARGET := iphone:clang:latest:15.0
ARCHS := arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KS

KS_FILES = Tweak.xm
KS_CFLAGS = -fobjc-arc -I./include -Wno-unused-function -Wno-deprecated-declarations
KS_LDFLAGS = -Wl,-force_load,./libs/libdobby.a -lc++ -fuse-ld=lld
KS_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk
