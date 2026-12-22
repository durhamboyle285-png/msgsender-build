# iPhone 5s · iOS 12.5.7（rootful）

1.4.0 使用独立的 `msgsender-events` 文件事件服务。短信 / iMessage 写入
`/var/mobile/Library/SMS/sms.db` 或 `sms.db-wal` 时，内核 vnode 事件触发读取和 Webhook
发送。无需启动「信息」App，也不再依赖 Sonar / Substrate 注入或旧 ChatKit 私有方法。

当前包版本为 **1.5.1**。首页顶部显示当前 App 二进制的版本号和编译时间（北京时间），
按文字实际高度布局，缩小编译信息与「运行状态」间的留白，窄屏换行时自动适配。
方便确认安装的是哪一次构建；日志及自检报告页左上角保留「返回」，日志清空操作放在右侧。

## 收信到发送

1. launchd 以 `mobile` 用户启动服务，同时监听 SMS 目录、数据库和 WAL 文件。
2. 写入事件合并约 150ms 后查询已提交的新行；同一次事件追加一次 350ms 的提交确认读取。
   读库失败最多进行五次有界重试，空闲时没有周期性查库。
3. 过滤通过的消息和新 ROWID 一起原子写入 `events.plist`，然后逐条发给飞书。
   只有 Webhook 明确返回成功才删除待发记录；失败保留，按 5s 至 300s 退避重试。
4. WAL checkpoint / 删除 / 重建由目录事件重新绑定监听。服务重启从保存的 ROWID 补读。
   首次安装以当前最大 ROWID 为基线，不重发此前短信；旧 `pending.json` 待发记录会迁移。

状态及队列位于 `/var/mobile/Library/Caches/MsgSender/`，日志为
`/var/mobile/Library/Logs/MsgSender.log`。Webhook、签名、正文及号码过滤仍在桌面 App / 设置面板配置。
旧 `HooksEnabled` / `PollingEnabled` 配置不再控制 5s 的服务。

## 本地连接配置

```bash
cp devices/iphone5s-ios12/.env.example devices/iphone5s-ios12/.env
```

在 `.env` 中填写 `DEVICE_IP`、`DEVICE_PORT`、`DEVICE_USER`、`DEVICE_PASS`。
实际 IP 只保存在该文件中，不编进二进制，不提交到 Git；改地址只需编辑 `.env`。
密码为空时使用 SSH 密钥或交互输入。Shell 环境变量优先于 `.env`；`DEVICE_ENV_FILE`
可指定另一份配置。Python 诊断工具也读取这份文件。

## WSL Ubuntu-18.04 编译与安装

WSL 项目路径为 `/opt/msg-sender`，Theos 默认为 `/root/theos`（或 `$HOME/theos`）。
首次准备环境：

```bash
PROXY=192.168.1.61:7890 bash tools/setup_ubuntu.sh
```

预编译 LLVM 依赖较新的 glibc。安装脚本对 Ubuntu 18.04 使用独立的 Ubuntu 20.04
运行库包装工具链，不升级系统 glibc；运行库只保存在 Theos 的 `toolchain/linux/ubuntu20-runtime/`。

```bash
cd /opt/msg-sender
git pull --ff-only                 # Windows 修改需先由你提交并推送
bash devices/iphone5s-ios12/build_and_install_5s.sh --package-only
bash devices/iphone5s-ios12/build_and_install_5s.sh
```

产物在 `devices/iphone5s-ios12/packages/`。安装脚本会停止旧 `msgsenderd`、撤销旧 LaunchDaemon
和 MobileSMS 注入文件，再启动 `com.msgsender.events`。不会删除用户的 Webhook 配置。
Ubuntu 18.04 的旧 scp 不支持 `-O`，脚本按 OpenSSH 版本自动选择。

## 验证

```bash
bash devices/iphone5s-ios12/verify_5s.sh
bash devices/iphone5s-ios12/verify_5s.sh self-test
bash devices/iphone5s-ios12/verify_5s.sh log
```

`self-test` 使用临时 WAL 数据库和假发送器，不更改真实短信、配置或状态，也不调用真实 Webhook。
覆盖首次跳过历史、WAL 提交、未提交事务、WAL 重建、失败队列持久化、重启补读、发出消息过滤及重复事件去重。
另覆盖启动时目录不可用及恢复后的监听重绑定。

正常状态：`mode=sms.db 文件事件（无轮询）`、`version=1.5.1`、`dbReadable=true`，
`watchCount` 至少为 2（目录及数据库，WAL 存在时为 3）。空闲时状态文件不刷新是正常情况。

手机上手动检查 / 重启：

```sh
launchctl list | grep com.msgsender.events
cat /var/mobile/Library/Caches/MsgSender/status.json
launchctl unload /Library/LaunchDaemons/com.msgsender.events.plist
launchctl load -w /Library/LaunchDaemons/com.msgsender.events.plist
```

## 锁屏和交付边界

服务使用 `ProcessType=Interactive`，处理事件时申请最多 25 秒的系统防休眠窗口；
没有事件时释放，不长期保持手机唤醒。这个窗口只能延长当前唤醒期，不能让已经完全休眠的 CPU 自行醒来。
真实短信通常会唤醒系统，但必须在这台 5s 上验证：锁屏熄屏放置 10–15 分钟后收到短信，
比较 `lastEventAt` 与机器人收到消息的时间，不打开「信息」App。

重启手机后首次解锁前，短信数据保护可能使数据库不可读；服务监听解锁通知后重试。
断网或机器人异常时队列会保留。若机器人已接收但响应丢失，或成功后本地落盘失败，重试可能重复发送：
外部 Webhook 不提供幂等确认，无法承诺严格 exactly-once。

两台设备共用 `core/src/MSEventService.[hm]` 和 `core/tests/MSEventSelfTest.m`，
不再保留轮询及 ChatKit 注入实现。7p 的 rootless 打包与安装差异见 [7p 文档](../iphone7p-ios15/README.md)。

## 消息模板更新

App 配置新增“设备名称”和“单独展示验证码”。卡片标题如 `📩 新消息 · 7P`，
正文不再重复标题，也不追加 SMS 服务名。
卡片底部同步显示 `MsgSender · 设备名称`；设备名留空时仅显示 `MsgSender`。
4/6 位数字验证码优先按语境提取、保留前导零，关闭正文时不另行展示验证码。旧待发记录兼容去除重复标题。
详细规则见 [主文档](../../README.md#设备来源与验证码)。
