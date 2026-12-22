#!/usr/bin/env python3
"""锁屏前后对比 msgsender-events 的实况（只读）。

    python tools/diag_lock.py                     # 读取本地设备 .env
    python tools/diag_lock.py <DEVICE_IP> root alpine

先跑一次当基线，锁屏放几分钟再跑一次，对比 lastEventAt / pid / 日志（空闲时状态不更新正常）。
"""

import datetime
import json
import re
import sys
import os
from device_config import require_device

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")

try:
    import paramiko
except ImportError:
    print("缺少 paramiko：pip install paramiko")
    raise SystemExit(1)

A = sys.argv[1:]
IP = A[0] if A else os.environ.get("DEVICE_IP", "")
USER = A[1] if len(A) >= 2 else os.environ.get("DEVICE_USER", "root")
PASSWORD = A[2] if len(A) >= 3 else os.environ.get("DEVICE_PASS") or None


def zsh(command):
    """设备上没有 bash，一律走 zsh -c；单引号按 POSIX 规则转义。"""
    command = "export PATH=/var/jb/usr/bin:/var/jb/usr/sbin:/usr/bin:/bin:/usr/sbin:/sbin; " + command
    escaped = command.replace("'", "'\\''")
    return "zsh -c '%s'" % escaped


def time_str(epoch):
    return datetime.datetime.utcfromtimestamp(epoch).strftime("%m-%d %H:%M:%S") + " UTC"

# 使用两台设备都有的 zsh；mobile 会话不一定能看到系统 launchd 域。
CMDS = [
    ("锁屏状态", "defaults read com.apple.springboard LockedState; "
                 "defaults read /var/mobile/Library/UserConfigurationProfiles/PublicInfo/"
                 "PublicInfo.plist 2>/dev/null | head -1"),
    ("当前时间", "date '+%Y-%m-%d %H:%M:%S %z'; echo monotonic=$(uptime)"),
    ("launchd 任务", "launchctl list | grep -i msgsender; echo '(mobile 会话无输出时请同时核对进程和状态)'"),
    ("进程实况", "ps -Axww | grep -i msgsender-events | grep -v grep"),
    ("状态文件", "cat /var/mobile/Library/Caches/MsgSender/status.json; echo"),

    ("日志尾部", "tail -c 4000 /var/mobile/Library/Logs/MsgSender.log"),
    ("daemon stderr", "tail -c 1500 /var/mobile/Library/Logs/MsgSenderEvents.err 2>/dev/null"),
    ("sms.db", "ls -l /var/mobile/Library/SMS/sms.db*"),
    ("事件队列", "ls -l /var/mobile/Library/Caches/MsgSender/events.plist"),
    ("MobileSMS", "ps -Axww | grep -E 'MobileSMS|ChatKit' | grep -v grep; echo '(以上为空=没在跑)'"),
    ("命令行出网", "ssh -o ConnectTimeout=6 -o StrictHostKeyChecking=no -T -p 443 "
                   "probe@open.feishu.cn 2>&1 | head -2"),
]


def main():
    client = paramiko.SSHClient()
    client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    require_device(IP)
    client.connect(IP, username=USER, password=PASSWORD, port=int(os.environ.get("DEVICE_PORT", "22")), timeout=15,
                   allow_agent=PASSWORD is None, look_for_keys=PASSWORD is None)
    print("== %s@%s ==" % (USER, IP))
    for label, cmd in CMDS:
        print("\n-- %s --" % label)
        text = ""
        stderr = ""
        try:
            _, out, err = client.exec_command(zsh(cmd), timeout=30)
            text = out.read().decode("utf-8", "replace").strip()
            stderr = err.read().decode("utf-8", "replace").strip()
        except Exception as e:
            print("执行失败：%s" % e)
            continue
        if label == "状态文件":
            try:
                status = json.loads(text)
                for private_key in ("lastSentTitle", "lastSentDetail", "hooksReport"):
                    status.pop(private_key, None)
                pretty = json.dumps(status, ensure_ascii=False, indent=2, sort_keys=True)
            except Exception:
                pretty = text
            for key in ("lastEventAt", "lastSentAt", "updatedAt", "modeSince"):
                m = re.search(r'"%s"\s*:\s*(\d+)' % key, text)
                if m:
                    pretty += "\n%s -> %s" % (key, time_str(int(m.group(1))))
            print(pretty or "(空)")
        else:
            for line in (text or "(空)").splitlines():
                print(line[:400])
        if stderr:
            print("stderr:", stderr[:300])
    client.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
