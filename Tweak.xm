TARGET := iphone:clang:latest:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KS
KS_FILES = Tweak.xm
KS_FRAMEWORKS = Foundation UIKit CoreGraphics QuartzCore
KS_CFLAGS = -fobjc-arc -I./include
KS_LDFLAGS = -L./libs -ldobby -Wl,-undefined,dynamic_lookup

include $(THEOS_MAKE_PATH)/tweak.mk
