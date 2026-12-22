// MsgSender — 短信/iMessage 新消息转发到飞书机器人

#import <Foundation/Foundation.h>

#import "MSLogger.h"
#import "MSConfig.h"
#import "MSValueReader.h"
#import "MSMessage.h"
#import "MSEventService.h"
#import "MSFeishuClient.h"
#import "MSStatus.h"
#import "MSNetworkPolicy.h"

/// 版本号由各设备目录的 Makefile 用 -DMS_PACKAGE_VERSION 传进来（要和自己的 control 对齐）；
/// core/ 只留一个兜底值，免得漏传时编不过。
#ifndef MS_PACKAGE_VERSION
#define MS_PACKAGE_VERSION "dev"
#endif

/// Build epoch comes from Make, independent of device time and build-host timezone.
#ifndef MS_BUILD_EPOCH
#define MS_BUILD_EPOCH 0
#endif
