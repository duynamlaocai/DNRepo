ARCHS = arm64
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = ChatGPT16Fix

ChatGPT16Fix_FILES = Tweak.m
ChatGPT16Fix_CFLAGS = -fobjc-arc -Wall -Wextra -Werror=return-type
ChatGPT16Fix_FRAMEWORKS = Foundation UIKit AVFoundation QuartzCore
ChatGPT16Fix_LDFLAGS = -Wl,-install_name,@executable_path/Frameworks/ChatGBeFree.dylib
ChatGPT16Fix_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/library.mk

after-all::
	@mkdir -p "$(THEOS_PROJECT_DIR)/dist"
	@cp "$(THEOS_OBJ_DIR)/ChatGPT16Fix.dylib" "$(THEOS_PROJECT_DIR)/dist/ChatGPT16Fix.dylib"

after-stage::
	@mkdir -p "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries"
	@cp "$(THEOS_PROJECT_DIR)/ChatGPT16Fix.plist" "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/ChatGPT16Fix.plist"
