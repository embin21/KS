TARGET := iphone:clang:latest:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = KS

KS_FILES = Tweak.xm
KS_CFLAGS = -fobjc-arc -O2 -I./include -Wno-unused-function -Wno-unused-variable -Wno-deprecated-declarations
KS_CCFLAGS = -fobjc-arc -O2 -I./include -Wno-unused-function -Wno-unused-variable -Wno-deprecated-declarations
KS_FRAMEWORKS = Foundation UIKit CoreGraphics QuartzCore
KS_LDFLAGS = -L./libs -ldobby -lc++ -Wl,-undefined,dynamic_lookup

include $(THEOS_MAKE_PATH)/tweak.mk
