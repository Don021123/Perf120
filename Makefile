TARGET := iphone:clang:latest:15.0
ARCHS = arm64e
INSTALL_TARGET_PROCESSES = Preferences SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = 0Perf120

0Perf120_FILES = Tweak.xm
0Perf120_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
0Perf120_FRAMEWORKS = Foundation CoreFoundation UIKit CoreGraphics QuartzCore AVFoundation CoreMedia
0Perf120_LIBRARIES = roothide

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk
