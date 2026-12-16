TARGET := iphone:clang:latest:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KS

KS_FILES = Tweak.xm
KS_CFLAGS = -fobjc-arc -O2
KS_LDFLAGS += -Wl,-undefined,dynamic_lookup
KS_FRAMEWORKS = Foundation UIKit CoreGraphics QuartzCore Security

include $(THEOS_MAKE_PATH)/tweak.mk
