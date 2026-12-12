TARGET := iphone:clang:latest:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KS

KS_FILES = Tweak.xm
KS_CFLAGS = -fobjc-arc
KS_FRAMEWORKS = Foundation UIKit CoreGraphics QuartzCore
KS_LIBRARIES = substrate
KS_LDFLAGS = -Wl,-undefined,dynamic_lookup

include $(THEOS_MAKE_PATH)/tweak.mk
