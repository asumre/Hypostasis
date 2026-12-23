# Pure Theos build for Hypostasis (no Xcode project, no xcodegen, no xcodebuild).
# Usage:
#   make -C theos package-ipa
#   THEOS=/opt/theos make -C theos package-ipa

ROOT := $(abspath ..)
IOS_DIR := $(ROOT)/ios
APP_SRC := $(IOS_DIR)/Hypostasis

export ARCHS = arm64
export TARGET = iphone:clang:17.0:17.0
THEOS_LEAN_AND_MEAN = 1

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = Hypostasis

Hypostasis_SWIFT_BRIDGING_HEADER = $(APP_SRC)/HypostasisBridge.h
Hypostasis_FILES = \
	$(filter-out $(APP_SRC)/DeviceInstaller.swift,$(wildcard $(APP_SRC)/*.swift)) \
	$(wildcard $(APP_SRC)/JIT/*.swift) \
	$(IOS_DIR)/HypostasisJITHelper/HypostasisJITMessages.swift \
	$(APP_SRC)/Native/hypostasis-brk.S \
	$(APP_SRC)/Native/hypostasis-ios-jit.c \
	$(APP_SRC)/Native/hypostasis-tl.c \
	$(APP_SRC)/Native/hypostasis-tl-app.m \
	$(APP_SRC)/Native/hypostasis-vm.c

Hypostasis_RESOURCE_DIRS = $(APP_SRC)/Resources
Hypostasis_PLIST_FILES = $(CURDIR)/Info.plist

Hypostasis_CFLAGS = \
	-std=c11 \
	-O2 \
	-I$(ROOT)/core \
	-I$(ROOT)/host \
	-I$(ROOT)/devices \
	-I$(APP_SRC)/Native

Hypostasis_OBJCFLAGS = -fobjc-arc

Hypostasis_SWIFTFLAGS = \
	-O \
	-swift-version 5 \
	-target arm64-apple-ios17.0

Hypostasis_FRAMEWORKS = \
	UIKit SwiftUI Foundation Metal IOSurface AudioToolbox AVFAudio \
	CoreFoundation QuartzCore CoreText ImageIO CoreVideo \
	UniformTypeIdentifiers GameController BackgroundTasks

Hypostasis_LIBRARIES = z compression iconv resolv bz2

DEPS_LIB := $(IOS_DIR)/deps/lib
BUILD_IOS := $(ROOT)/build/ios

Hypostasis_LDFLAGS = \
	-L$(BUILD_IOS) \
	-L$(DEPS_LIB) \
	-lhypostasisvm \
	-lhypostasisrestore \
	-lhypostasistl \
	-lslirp \
	-lglib-2.0 \
	-lintl \
	-lpcre2-8 \
	-lhusk_rppairing \
	-ObjC

Hypostasis_CODESIGN_FLAGS = -S$(APP_SRC)/Hypostasis.trollstore.entitlements

include $(THEOS_MAKE_PATH)/application.mk

APP_STAGE_DIR := $(THEOS_OBJ_DIR)/$(APPLICATION_NAME).app

before-Hypostasis-stage::
	@mkdir -p "$(APP_STAGE_DIR)"
	@cp "$(CURDIR)/Info.plist" "$(APP_STAGE_DIR)/Info.plist"
	@if [ -f "$(ROOT)/build/hypostasis-agent.gz" ]; then cp "$(ROOT)/build/hypostasis-agent.gz" "$(APP_STAGE_DIR)/hypostasis-agent.gz"; fi

.PHONY: package-ipa
package-ipa: all
	@bash "$(CURDIR)/package_ipa.sh" "$(APP_STAGE_DIR)" "$(ROOT)/dist" "$(APP_SRC)/Hypostasis.entitlements" "$(APP_SRC)/Hypostasis.trollstore.entitlements" "$(ROOT)"
