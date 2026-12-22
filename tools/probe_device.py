#!/usr/bin/env python3
"""探测越狱 iPhone 环境（只读，不写手机、不下载数据库）。

    python3 tools/probe_device.py                 # 从 devices/iphone5s-ios12/.env 读取连接配置
    python3 tools/probe_device.py <DEVICE_IP> root 你的密码
"""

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

ARGS = sys.argv[1:]
IP = ARGS[0] if len(ARGS) >= 1 else os.environ.get("DEVICE_IP", "")
USERS = ARGS[1:-1] if len(ARGS) >= 3 else [os.environ.get("DEVICE_USER", "root")]
PASSWORD = ARGS[-1] if len(ARGS) >= 3 else os.environ.get("DEVICE_PASS") or None

DB = "/var/mobile/Library/SMS/sms.db"
PRAGMA = """sqlite3 -readonly %s "select group_concat(name, ', ') from pragma_table_info('%s');" 2>&1"""

COMMANDS = [
    ("系统", "uname -a; sw_vers 2>/dev/null"),
    ("注入框架", "ls -d /usr/lib/TweakInject /Library/MobileSubstrate 2>/dev/null; "
               "ls /Library/MobileSubstrate/DynamicLibraries 2>/dev/null | head -20; "
               "ls -l /usr/lib/libsubstrate.dylib /usr/lib/libsubstitute.dylib 2>/dev/null"),
    ("PreferenceLoader", "ls -d /Library/PreferenceLoader /Library/PreferenceBundles 2>/dev/null"),
    ("可用命令", "which sqlite3 python3 python perl curl dpkg 2>/dev/null"),
    ("sms.db", "ls -l " + DB),
    ("sms.db 里的表", "sqlite3 -readonly %s '.tables' 2>&1 | head -5" % DB),
    ("message 列", PRAGMA % (DB, "message")),
    ("handle 列", PRAGMA % (DB, "handle")),
    ("person 列", PRAGMA % (DB, "person")),
    ("chat 列", PRAGMA % (DB, "chat")),
    ("chat_message_join 列", PRAGMA % (DB, "chat_message_join")),
    ("有没有 attachment_count", "sqlite3 -readonly %s \"select count(*) from pragma_table_info('message') "
                              "where name='attachment_count';\" 2>&1" % DB),
    ("最大 ROWID", "sqlite3 -readonly %s \"select max(rowid) from message;\" 2>&1" % DB),
    ("MobileSMS 进程", "pgrep -x MobileSMS || echo '(未运行)'"),
]


def try_connect(user, password):
    client = paramiko.SSHClient()
    client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    kwargs = {"allow_agent": PASSWORD is None, "look_for_keys": PASSWORD is None, "timeout": 12,
              "port": int(os.environ.get("DEVICE_PORT", "22"))}
    client.connect(IP, username=user, password=password, **kwargs)
    return client


def connect(user, password):
    try:
        return try_connect(user, password)
    except Exception as error:
        last = error
    print("  %s: %s: %s" % (user, type(last).__name__, last))
    return None


def main():
    require_device(IP)
    print("== 连接 %s ==" % IP)
    client = None
    for user in USERS:
        client = connect(user, PASSWORD)
        if client:
            print("登录成功：%s@%s" % (user, IP))
            break
    if client is None:
        print("所有账号都登录失败。确认 Sileo 装了 OpenSSH，密码是越狱时设置的那个。")
        return 1

    for label, command in COMMANDS:
        print("\n-- %s --" % label)
        try:
            _, stdout, stderr = client.exec_command(command, timeout=25)
            out = stdout.read().decode("utf-8", "replace").strip()
            err = stderr.read().decode("utf-8", "replace").strip()
        except Exception as error:
            print("执行失败：%s" % error)
            continue
        print(out if out else "(空)")
        if err:
            print("stderr:", err[:300])
    client.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
