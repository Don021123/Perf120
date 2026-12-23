include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = ThermoHzPrefs

ThermoHzPrefs_FILES = THPrefsStore.mm THAppPickerController.m THMainTableController.m THRootListController.m
ThermoHzPrefs_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore
ThermoHzPrefs_LIBRARIES = roothide
ThermoHzPrefs_INSTALL_PATH = /Library/PreferenceBundles
ThermoHzPrefs_CFLAGS = -fobjc-arc -Wall
ThermoHzPrefs_LDFLAGS = -FStubs -framework Preferences

include $(THEOS_MAKE_PATH)/bundle.mk
