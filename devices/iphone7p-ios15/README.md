# iPhone 7 Plus · iOS 15.8.5（Dopamine rootless）

当前版本 **2.2.1**。与 5s 共用 `core/src/MSEventService.[hm]` 和
`core/tests/MSEventSelfTest.m`，旧 `msgsenderd` 轮询、ChatKit hook、运行时 probe 已移除。
无需启动“信息”App，也无需 ElleKit / Substrate 注入来接收短信事件。

首页版本与编译时间按文字实际高度布局，缩小与「运行状态」之间的留白，窄屏换行时自动适配。

## 环境与目录

- iPhone9,2 / A10，iOS 15.8.5，Dopamine rootless；编译 `arm64`，包架构 `iphoneos-arm64`。
- 越狱根为 `/var/jb`，不向 rootful `/usr` 或 `/Library` 安装。
- 服务：`/var/jb/usr/bin/msgsender-events`。
- 任务：`/var/jb/Library/LaunchDaemons/com.msgsender.events.plist`，以 `mobile` 运行。
- App：`/var/jb/Applications/MsgSender.app`，顶部显示二进制版本与编译时间。
- 配置：`/var/mobile/Library/Preferences/com.msgsender.plist`。
- 队列 / 状态：`/var/mobile/Library/Caches/MsgSender/events.plist` / `status.json`。
- 日志：`/var/mobile/Library/Logs/MsgSender.log`、`MsgSenderEvents.out`、`MsgSenderEvents.err`。

Makefile 只构建事件服务和 App。Theos rootless 模块给包文件加 `/var/jb` 前缀，
而 launchd plist、维护脚本里的路径明确使用设备实际路径。
两边 SQL 均使用 `handle.id`、`chat.display_name` 和附件关联表计数，
不依赖不存在的 `person` 表 / `attachment_count` 列。

## 本地连接配置

```bash
cp devices/iphone7p-ios15/.env.example devices/iphone7p-ios15/.env
```

编辑 `.env` 填写 `DEVICE_IP`（该手机当前地址已写入本地文件）、`DEVICE_PORT`、
`DEVICE_USER=mobile`、`DEVICE_PASS`。不要把真实凭据写到 tracked 文件。

- SSH 密钥 / 交互登录时留空 `DEVICE_PASS`。
- 通过 mobile 安装使用 sudo，`DEVICE_SUDO_PASS` 默认取 SSH 密码。
- `DEVICE_INSTALL=0` 只上传 deb 后交给 Sileo 安装；默认自动安装。
- Shell 环境变量优先，`DEVICE_ENV_FILE` 可指定外部文件。
- `.env` 是可信的本地 Bash 文件；密码含特殊字符时加引号。

## WSL Ubuntu-18.04 编译与安装

```bash
cd /opt/msg-sender
# 在你提交推送后 git pull --ff-only；当前未提交修改可直接同步到 WSL 测试
export THEOS=/root/theos
bash devices/iphone7p-ios15/build_and_push_7p.sh --package-only
bash devices/iphone7p-ios15/build_and_push_7p.sh
```

要求 `$THEOS/vendor/mod/rootless` 存在。
Ubuntu 18.04 工具链准备见 [5s 文档](../iphone5s-ios12/README.md)，使用独立运行库，不升级系统 glibc。
产物：`packages/com.tot.msgsender15_2.2.1_iphoneos-arm64.deb`。

安装脚本核对架构、上传 `/var/mobile/Media/msgsender-7p.deb`，然后用 root dpkg 或 mobile sudo 安装。
密码通过 stdin / sshpass 环境变量传递，不放进远程命令参数。
维护脚本停止旧轮询任务和进程、删除旧注入文件、保留配置与待发消息、启动事件服务并注册 App。
旧 App 容器内的 suite 配置会在新 App 首次打开时迁移到共享文件，不覆盖已存在的共享配置；
今后 App 直接原子写入该共享文件，避免 iOS15 的容器偏好设置与守护进程配置不一致。
App 和服务均签入 `com.apple.private.security.storage.Messages`，允许访问 iOS15 的短信保护目录。
升级会退出旧 App，下次打开才会载入新版本；不需要 respring。

## 收信逻辑与验证

文件事件监听 SMS 目录、`sms.db`、`sms.db-wal`（不监听 `-shm`）。
写入事件触发 150ms 合并读取，额外 350ms 确认提交；读库失败有界重试，不存在空闲周期性查库。
水位线和待发队列一起原子落盘，Webhook 成功才出队，失败按 5–300 秒退避。
首次启用跳过历史；重启补读停机期间新消息；旧 `pending.json` 会迁移。

```bash
bash devices/iphone7p-ios15/verify_7p.sh
bash devices/iphone7p-ios15/verify_7p.sh self-test
bash devices/iphone7p-ios15/verify_7p.sh log
```

`self-test` 不用真实短信或 Webhook，覆盖首次跳过历史、WAL 提交、未提交事务、
提交竞争、WAL 重建、失败队列持久化、重启补读 / 发出消息过滤、重复文件事件去重。
另覆盖启动时短信目录不可用、恢复后重新绑定监听并接收后续写入。

正常状态：版本 `2.2.1`、模式 `sms.db 文件事件（无轮询）`、`dbReadable=true`、
`watchCount>=2`（WAL 存在通常为 3），旧 `msgsenderd` 不再运行。
空闲时状态时间不刷新是正常情况，不再检查 polling tick / hook 心跳。
SSH mobile 会话可能看不到系统 launchd 任务列表，核对进程和状态，或 sudo 查看。

## 锁屏边界与排障

处理事件时尝试申请最多 25 秒防休眠窗口，不能用它主动唤醒完全休眠的 CPU。
重启后首次解锁前数据库可能受保护，解锁通知触发重试。
必须在此手机熄屏放置 10–15 分钟后发真实短信验证；不要打开“信息”或持续 SSH，
避免验证操作本身把设备唤醒。文件事件改造不等于保证所有情况下即时到达。
响应丢失 / 成功后本地落盘失败可能重复推送，不承诺严格 exactly-once。

| 现象 | 检查 |
| --- | --- |
| 架构不匹配 | deb 必须为 `iphoneos-arm64`，不要安装 5s 的包 |
| App 读不了共享文件 | 检查 `/var/jb/Applications` 路径及 App no-sandbox 签名；运行 App 一键自检 |
| 服务没启动 | 检查 rootless launchd plist、可执行权限和 `MsgSenderEvents.err` |
| 读库失败 | 先解锁，再检查 mobile 对 SMS 目录 / DB / WAL 的权限和状态 `lastDbError` |
| -1009 / 域名解析失败 | App 和服务启动时尝试修复 CommCenter 数据策略，使用 App 分层网络自检 |
| 顶部仍是旧版本 | 彻底退出 App 再打开，核对编译时间和服务版本；必要时重新安装 |

两台设备改动共享 `core/`，5s 保持 rootful 打包和现有版本，7p 单独 rootless 打包。

## 消息模板更新

App 配置新增“设备名称”和“单独展示验证码”。卡片标题如 `📩 新消息 · 7P`，
正文不再重复标题，也不追加 SMS 服务名。
卡片底部同步显示 `MsgSender · 设备名称`；设备名留空时仅显示 `MsgSender`。
4/6 位数字验证码优先按语境提取、保留前导零，关闭正文时不另行展示验证码。旧待发记录兼容去除重复标题。
详细规则见 [主文档](../../README.md#设备来源与验证码)。
