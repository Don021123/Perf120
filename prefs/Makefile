TARGET := iphone:clang:latest:15.0
ARCHS = arm64e

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = Perf120Prefs

Perf120Prefs_FILES = P120RootListController.mm
Perf120Prefs_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore
Perf120Prefs_PRIVATE_FRAMEWORKS = Preferences
Perf120Prefs_LIBRARIES = roothide
Perf120Prefs_INSTALL_PATH = /Library/PreferenceBundles
Perf120Prefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations

include $(THEOS_MAKE_PATH)/bundle.mk

internal-stage::
	$(ECHO_NOTHING)mkdir -p $(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)/Library/PreferenceLoader/Preferences$(ECHO_END)
	$(ECHO_NOTHING)cp entry.plist $(THEOS_STAGING_DIR)$(THEOS_PACKAGE_INSTALL_PREFIX)/Library/PreferenceLoader/Preferences/Perf120.plist$(ECHO_END)
