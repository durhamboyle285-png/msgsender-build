ARCHS = arm64
# iPhone 5s = A7，只有 arm64；系统 iOS 12.5.7，rootful（文件都装在 /usr、/Applications 下）
TARGET = iphone:clang:latest:12.0

include $(THEOS)/makefiles/common.mk

# 共享界面、发送及 vnode 事件服务在 core/，机型打包配置在本目录。
CORE = ../../core
# 版本号只写在 control 里，编进二进制后 status.json 和日志里的版本才不会和包对不上
MS_VERSION := $(shell sed -n 's/^Version:[[:space:]]*//p' control)
ifndef MS_BUILD_EPOCH
MS_BUILD_EPOCH := $(shell date +%s)
endif
export MS_BUILD_EPOCH
# iOS12 and iOS15 share the standalone vnode event service, with no polling implementation.
MS_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-variable \
            -DMS_PACKAGE_VERSION=\"$(MS_VERSION)\" \
            -DMS_BUILD_EPOCH=$(MS_BUILD_EPOCH) \
            -I$(CORE)/src -I$(CORE)/ui

MS_CORE_SRC = $(CORE)/src/MSLogger.m \
              $(CORE)/src/MSConfig.m \
              $(CORE)/src/MSValueReader.m \
              $(CORE)/src/MSMessage.m \
              $(CORE)/src/MSFeishuClient.m \
              $(CORE)/src/MSStatus.m
# 桌面 App 自己也要能出网（它是自建 bundle），还要分层探网络
MS_POLICY_SRC = $(CORE)/src/MSNetworkPolicy.m
MS_NETPROBE_SRC = $(CORE)/src/MSNetProbe.m
MS_UI_SRC = $(CORE)/ui/MSAppDelegate.m \
            $(CORE)/ui/MSHomeViewController.m \
            $(CORE)/ui/MSLogViewController.m

# No private ChatKit selectors or injection framework required.
TOOL_NAME = msgsender-events
msgsender-events_FILES = daemon_main.m $(CORE)/src/MSEventService.m $(CORE)/tests/MSEventSelfTest.m $(CORE)/tests/MSMessageSelfTest.m $(MS_CORE_SRC) $(MS_POLICY_SRC)
msgsender-events_CFLAGS = $(MS_CFLAGS)
msgsender-events_FRAMEWORKS = Foundation UIKit
msgsender-events_LIBRARIES = sqlite3
msgsender-events_INSTALL_PATH = /usr/bin
msgsender-events_CODESIGN_FLAGS = -Ssigning/daemon.entitlements.plist

include $(THEOS_MAKE_PATH)/tool.mk

# 桌面 App：bundle 叫 MsgSender（.app 目录名），可执行文件叫 MsgSenderApp，
# 保留原来的桌面 App bundle / 可执行文件名称，升级时不用迁移配置。
APPLICATION_NAME = MsgSenderApp
MsgSenderApp_BUNDLE_NAME = MsgSender
MsgSenderApp_FILES = app_main.m $(MS_UI_SRC) $(MS_CORE_SRC) $(MS_POLICY_SRC) $(MS_NETPROBE_SRC)
MsgSenderApp_CFLAGS = $(MS_CFLAGS)
MsgSenderApp_FRAMEWORKS = Foundation UIKit SystemConfiguration
MsgSenderApp_LIBRARIES = sqlite3
MsgSenderApp_INSTALL_PATH = /Applications
# 一个 Makefile 里有多个 bundle 型实例时，资源目录要各自点名（默认的 Resources/ 会撞车）
MsgSenderApp_RESOURCE_DIRS = app

include $(THEOS_MAKE_PATH)/application.mk

# 设置面板（PreferenceLoader）：自己的 Makefile 和资源，5s 装了 preferenceloader 才会出现
SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk

# after-package/before-package 都是 theos 的钩子，这里借它给产物补签名：
# 没有 platform-application 的话 App 会被塞进自己的容器，读不到插件写的配置和日志
before-package::
	@echo "==> 给 MsgSender.app 签 platform-application + 联网策略权限"
	$(TARGET_CODESIGN) -S$(THEOS_PROJECT_DIR)/signing/app.entitlements.plist \
		"$(THEOS_STAGING_DIR)/Applications/MsgSender.app/MsgSenderApp"

# make install / make do 时用（也可以跑 devices/iphone5s-ios12/build_and_install_5s.sh）
ifneq ($(wildcard .env),)
include .env
endif
THEOS_DEVICE_IP ?= $(DEVICE_IP)
THEOS_DEVICE_PORT ?= $(if $(DEVICE_PORT),$(DEVICE_PORT),22)
THEOS_DEVICE_USER ?= $(if $(DEVICE_USER),$(DEVICE_USER),root)

after-install::
	install.exec "launchctl kickstart -k system/com.msgsender.events 2>/dev/null; true"
