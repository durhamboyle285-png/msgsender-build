ARCHS = arm64
TARGET = iphone:clang:latest:12.0

include $(THEOS)/makefiles/common.mk

# 设置面板（PreferenceLoader 的 bundle）。只跟 5s 这套一起打包：
# 7p 那台没装 preferenceloader，配置直接用桌面 App 填。
BUNDLE_NAME = MsgSenderPrefs
MsgSenderPrefs_FILES = MSPrefsListController.m \
                       ../../../core/src/MSConfig.m \
                       ../../../core/src/MSLogger.m \
                       ../../../core/src/MSStatus.m \
                       ../../../core/src/MSValueReader.m \
                       ../../../core/src/MSMessage.m \
                       ../../../core/src/MSFeishuClient.m
# MSStatus.m 里会写 status.json 的 version 字段，版本号还是从 ../control 拿，别让它写成兜底的 "dev"
MsgSenderPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations \
                        \
                        -DMS_PACKAGE_VERSION=\"$(shell sed -n 's/^Version:[[:space:]]*//p' ../control)\" \
                        -I../../../core/src
MsgSenderPrefs_FRAMEWORKS = Foundation UIKit
MsgSenderPrefs_PRIVATE_FRAMEWORKS = Preferences
MsgSenderPrefs_INSTALL_PATH = /Library/PreferenceBundles

include $(THEOS_MAKE_PATH)/bundle.mk
