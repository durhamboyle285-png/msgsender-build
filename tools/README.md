# tools/ — 两台设备共用的辅助工具

设备地址和凭据读取本地 `.env`，不在源码中预设。Python 默认选 5s，切换 7p：

```bash
DEVICE_PROFILE=7p python3 tools/diag_lock.py
DEVICE_PROFILE=7p python3 tools/watch_ticks.py 10 30
# 或 DEVICE_ENV_FILE=/absolute/path/to/device.env python3 tools/probe_device.py
```

PowerShell：先 `$env:DEVICE_PROFILE = "7p"`，再执行 Python。
创建 `.env` 时复制各设备的 `.env.example`；环境变量优先于文件。
Shell 构建 / verify 脚本直接读取自己设备目录的 `.env`，共用 `tools/device_env.sh`。

| 工具 | 用途 / 副作用 |
| --- | --- |
| `setup_ubuntu.sh` | 安装 Theos / SDK / 工具链到构建机；慢时设置 `PROXY=192.168.1.61:7890` |
| `test_feishu_webhook.py` | 从电脑实际发送测试消息，验证机器人配置 |
| `probe_device.py` | 只读探测系统、越狱、包管理、命令可用性 |
| `sms_db_probe.py` | 复制短信库及 WAL 到手机 `/tmp` 再下载分析，默认清理本次快照；`--keep` 保留，`--push` 实际推送。快照期间并发写入可能造成不一致，仅用于手动诊断 |
| `watch_ticks.py` | 名称为兼容保留，现只采样事件时间、ROWID 水位线、待发数及进程，不再检查轮询 tick；不读短信库 |
| `diag_lock.py` | 只读检查事件服务进程、状态、日志与文件权限，不输出 Webhook 配置 |
| `make_icon.ps1` | 本地生成并同步两台设备的 App 图标 |

`watch_ticks.py` 会反复 SSH 唤醒手机，**不能证明长期休眠下收信正常**。
正式锁屏验收应断开 SSH、熄屏放置 10–15 分钟后发短信，再核对事件与机器人收信时间。
日志 / 短信快照可能含正文、号码，请不要公开原始报告。

设备构建与真机 fixture 测试：

- 5s：`devices/iphone5s-ios12/build_and_install_5s.sh` / `verify_5s.sh self-test`
- 7p：`devices/iphone7p-ios15/build_and_push_7p.sh` / `verify_7p.sh self-test`
