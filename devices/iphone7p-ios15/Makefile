ARCHS = arm64
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME = rootless
include $(THEOS)/makefiles/common.mk

CORE = ../../core
MS_VERSION := $(shell sed -n 's/^Version:[[:space:]]*//p' control)
ifndef MS_BUILD_EPOCH
MS_BUILD_EPOCH := $(shell date +%s)
endif
export MS_BUILD_EPOCH
MS_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-variable \
            -DMS_PACKAGE_VERSION=\"$(MS_VERSION)\" \
            -DMS_BUILD_EPOCH=$(MS_BUILD_EPOCH) -I$(CORE)/src -I$(CORE)/ui
MS_CORE_SRC = $(CORE)/src/MSLogger.m $(CORE)/src/MSConfig.m \
              $(CORE)/src/MSValueReader.m $(CORE)/src/MSMessage.m \
              $(CORE)/src/MSFeishuClient.m $(CORE)/src/MSStatus.m
MS_POLICY_SRC = $(CORE)/src/MSNetworkPolicy.m
MS_UI_SRC = $(CORE)/ui/MSAppDelegate.m $(CORE)/ui/MSHomeViewController.m $(CORE)/ui/MSLogViewController.m

# Same event service and fixture tests as iOS12; only installation/signing is rootless.
TOOL_NAME = msgsender-events
msgsender-events_FILES = daemon_main.m $(CORE)/src/MSEventService.m $(CORE)/tests/MSEventSelfTest.m $(CORE)/tests/MSMessageSelfTest.m $(MS_CORE_SRC) $(MS_POLICY_SRC)
msgsender-events_CFLAGS = $(MS_CFLAGS)
msgsender-events_FRAMEWORKS = Foundation UIKit
msgsender-events_LIBRARIES = sqlite3
msgsender-events_INSTALL_PATH = /usr/bin
msgsender-events_CODESIGN_FLAGS = -Ssigning/daemon.entitlements.plist
include $(THEOS_MAKE_PATH)/tool.mk

APPLICATION_NAME = MsgSenderApp
MsgSenderApp_BUNDLE_NAME = MsgSender
MsgSenderApp_FILES = app_main.m $(MS_UI_SRC) $(MS_CORE_SRC) $(MS_POLICY_SRC) $(CORE)/src/MSNetProbe.m
MsgSenderApp_CFLAGS = $(MS_CFLAGS)
MsgSenderApp_FRAMEWORKS = Foundation UIKit SystemConfiguration
MsgSenderApp_LIBRARIES = sqlite3
MsgSenderApp_INSTALL_PATH = /Applications
MsgSenderApp_RESOURCE_DIRS = app
include $(THEOS_MAKE_PATH)/application.mk

before-package::
	$(TARGET_CODESIGN) -S$(THEOS_PROJECT_DIR)/signing/app.entitlements.plist \
		"$(THEOS_STAGING_DIR)/Applications/MsgSender.app/MsgSenderApp"

ifneq ($(wildcard .env),)
include .env
endif
THEOS_DEVICE_IP ?= $(DEVICE_IP)
THEOS_DEVICE_PORT ?= $(if $(DEVICE_PORT),$(DEVICE_PORT),22)
THEOS_DEVICE_USER ?= $(if $(DEVICE_USER),$(DEVICE_USER),mobile)
