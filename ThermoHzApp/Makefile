include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = ThermoHzApp

ThermoHzApp_FILES = $(wildcard *.m *.mm)
ThermoHzApp_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore
ThermoHzApp_LIBRARIES = roothide
ThermoHzApp_CFLAGS = -fobjc-arc -Wall
ThermoHzApp_CODESIGN_FLAGS = -Sentitlements.plist
ThermoHzApp_INSTALL_PATH = /Applications

include $(THEOS_MAKE_PATH)/application.mk
