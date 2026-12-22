#!/usr/bin/env python3
"""采样事件服务的状态与进程（兼容保留旧脚本名，不检查轮询）。
注意：反复 SSH 会干扰手机休眠，不用于证明长期熄屏到达延迟。

    python tools/watch_ticks.py            # 默认 10 次 × 30s
    python tools/watch_ticks.py 20 30      # 次数 / 间隔秒

连哪台机器用环境变量覆盖：DEVICE_IP / DEVICE_USER / DEVICE_PASS（默认读取 devices/iphone5s-ios12/.env）。
只读，不往手机写任何东西。
"""

from device_config import require_device

import datetime
import json
import os
import sys
import time

try:
    import paramiko
except ImportError:
    print("缺少 paramiko：pip install paramiko")
    raise SystemExit(1)

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")

A = sys.argv[1:]
# 默认读取 5s .env；DEVICE_PROFILE=7p 或 DEVICE_ENV_FILE 可切换设备。
IP = os.environ.get("DEVICE_IP", "")
USER = os.environ.get("DEVICE_USER", "root")
PASSWORD = os.environ.get("DEVICE_PASS") or None
ROUNDS = int(A[0]) if A else 10
GAP = int(A[1]) if len(A) >= 2 else 30
STATUS = "/var/mobile/Library/Caches/MsgSender/status.json"



def hhmmss(epoch):
    if not epoch:
        return "—"
    return datetime.datetime.fromtimestamp(epoch).strftime("%H:%M:%S")


def clock():
    return datetime.datetime.now().strftime("%H:%M:%S")


def connect():
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    require_device(IP)
    c.connect(IP, username=USER, password=PASSWORD, port=int(os.environ.get("DEVICE_PORT", "22")), timeout=8,
              allow_agent=PASSWORD is None, look_for_keys=PASSWORD is None)
    # dropbear 会在每条 exec 后关掉 session，transport 上也得保活
    c.get_transport().set_keepalive(5)
    return c


def run(client, command, timeout=12):
    """返回 (stdout, 耗时秒)。设备上没有 bash，一律 zsh -c。

    直接开 exec channel 而不用 exec_command：dropbear 上后者偶尔拿不到 stdin。
    """
    t0 = time.time()
    chan = None
    try:
        chan = client.get_transport().open_session(timeout=timeout)
        chan.settimeout(timeout)
        chan.exec_command("zsh -c '%s'" % command.replace("'", "'\\''"))
        buf = b""
        while True:
            try:
                chunk = chan.recv(4096)
            except Exception:
                break
            if not chunk:
                break
            buf += chunk
        return buf.decode("utf-8", "replace").strip(), time.time() - t0
    except Exception as e:
        return "!! %s: %s" % (type(e).__name__, str(e)[:60]), time.time() - t0
    finally:
        if chan:
            chan.close()


def main():
    print("== 每 %ds 采一次，共 %d 次，从 %s 开始 ==" % (GAP, ROUNDS, clock()))
    print("   conn= 这条采样的 SSH 握手+命令总耗时")
    print("   event= 最近文件事件，sent= 上次成功推送；空闲时 event 不变是正常的\n")
    prev_event = None
    prev_sent = None
    for i in range(ROUNDS):
        # dropbear 会很快关掉空闲连接，所以每次采样都重连一次，别复用
        t0 = time.time()
        client = None
        try:
            client = connect()
        except Exception as e:
            print("[%s] SSH 连不上（%.1fs）：%s  ← 连 SSH 都要等，说明整机在打盹" % (
                clock(), time.time() - t0, e))
            time.sleep(GAP)
            continue
        # 空闲事件服务不消耗 CPU 是正常的；这里只帮助观察进程是否存在。
        raw, _ = run(client, "cat %s; echo '###'; ps -Axww | grep msgsender-events | grep -v grep" % STATUS)
        conn_dt = time.time() - t0
        client.close()
        body, _, proc = raw.partition("###")
        try:
            st = json.loads(body)
        except Exception:
            print("[%s] conn=%.2fs  读不到状态文件：%s" % (clock(), conn_dt, raw[:160]))
            time.sleep(GAP)
            continue
        event = int(st.get("lastEventAt", 0))
        sent = int(st.get("lastSentAt", 0))
        gap_event = event - prev_event if prev_event else 0
        gap_sent = sent - prev_sent if prev_sent else 0
        mark = ""
        if conn_dt > 5:
            mark += "  ← SSH 这条花了 %.1fs" % conn_dt
        if prev_sent and gap_sent > 90:
            mark += "  ← 距上次成功推送 %ds" % gap_sent
        print("[%s] conn=%5.2fs | event=%s(+%ds) sent=%s(+%ds) | sent=%s fail=%s rowid=%s%s" % (
            clock(), conn_dt, hhmmss(event), gap_event, hhmmss(sent), gap_sent,
            st.get("sentTotal"), st.get("failTotal"), st.get("latestRowId"), mark))
        print("        mode=%s watermark=%s pending=%s watches=%s" % (
            st.get("mode"), st.get("watermark"), st.get("pending"), st.get("watchCount")))
        if proc.strip():
            print("        %s" % proc.strip()[:150])
        if st.get("lastError"):
            print("        lastError: %s" % str(st["lastError"])[:200])
        prev_event, prev_sent = event, sent
        if i < ROUNDS - 1:
            time.sleep(GAP)
    return 0


if __name__ == "__main__":
    sys.exit(main())
