#!/usr/bin/env python3
"""把手机上只读快照出来的 sms.db(+ -wal/-shm) 在本地解析，用来手动诊断短信库结构（不是运行时轮询）。

用法：
    python tools/sms_db_probe.py            # 表结构 + 最近 3 条
    python tools/sms_db_probe.py -n 10      # 最近 10 条
    python tools/sms_db_probe.py --keep     # 保留本地快照（默认解析完删掉）

手机侧只执行 cp 到 /tmp，不写 /var/mobile/Library/SMS，也不改数据库。

iPhone 5s / iOS 12.5.7 实测结论（2026-11-01）：
  - 主库只有 4KB，数据全在 sms.db-wal 里，所以必须把 -wal 一起拷回来才能看到内容；
  - message.date / date_delivered 是「纳秒 @ 2001-01-01」，date_read 是「秒 @ 2001」；
  - handle 的地址列叫 id，没有新版本的 UNIQUE_NAME；这张库里根本没有 person 表（拿不到联系人姓名）；
  - 没有 message.attachment_count，附件数要从 message_attachment_join 数；
  - chat.room_name / chat.display_name 和 chat_message_join.chat_id 都在，群名可读。
"""

import argparse
import os
import shutil
import sqlite3
import sys
import tempfile

from device_config import require_device

import paramiko

HOST = os.environ.get("DEVICE_IP", "")
USER = os.environ.get("DEVICE_USER", "root")
PASSWORD = os.environ.get("DEVICE_PASS") or None
SRC_DIR = "/var/mobile/Library/SMS"
# #0 的地址 / 附件字段与 core/src/MSEventService.m 一致；其它变体仅作手动诊断
# #0 是这台 iPhone 5s / iOS 12.5.7 实测可用的写法：handle 的地址列叫 id，没有 person 表
MESSAGE_SQLS = [
    "SELECT m.ROWID, m.GUID, m.text, m.date, m.is_from_me, m.service, "
    "IFNULL(h.id, ''), '', "
    "(SELECT COUNT(*) FROM message_attachment_join a WHERE a.message_id = m.ROWID) "
    "FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id "
    "WHERE m.ROWID > ? ORDER BY m.ROWID ASC LIMIT ?",
    "SELECT m.ROWID, m.GUID, m.text, m.date, m.is_from_me, m.service, "
    "IFNULL(h.UNIQUE_NAME, ''), '', IFNULL(m.attachment_count, 0) "
    "FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id "
    "WHERE m.ROWID > ? ORDER BY m.ROWID ASC LIMIT ?",
    "SELECT m.ROWID, m.GUID, m.text, m.date, m.is_from_me, m.service, "
    "COALESCE(h.id, h.uncanonicalized_id, ''), '', 0 "
    "FROM message m LEFT JOIN handle h ON h.ROWID = m.handle_id "
    "WHERE m.ROWID > ? ORDER BY m.ROWID ASC LIMIT ?",
]
GROUP_SQLS = [
    # Runtime uses display_name, so try that before the older room-name variants.
    "SELECT IFNULL(c.display_name, '') FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID "
    "WHERE j.message_id = ? LIMIT 1",
    "SELECT IFNULL(c.ROOM_NAME, '') FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID "
    "WHERE j.message_id = ? LIMIT 1",
    "SELECT IFNULL(c.ROOM_NAME, '') FROM chat c JOIN chat_message_join j ON j.ROWID = c.ROWID "
    "WHERE j.message_id = ? LIMIT 1",
]


def snapshot(workdir):
    """cp 到手机 /tmp 再拉回本地；-wal 里才是真数据，必须一起拷。"""
    require_device(HOST)
    ssh = paramiko.SSHClient()
    ssh.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    ssh.connect(HOST, username=USER, password=PASSWORD, port=int(os.environ.get("DEVICE_PORT", "22")), timeout=25,
                allow_agent=PASSWORD is None, look_for_keys=PASSWORD is None)
    staged = []
    for name in ("sms.db", "sms.db-wal", "sms.db-shm"):
        cmd = ("cp %s/%s /tmp/probe_%s 2>/dev/null && chmod 644 /tmp/probe_%s && echo staged"
               % (SRC_DIR, name, name, name))
        _, out, err = ssh.exec_command(cmd, timeout=60)
        if "staged" in out.read().decode():
            staged.append(name)
    sftp = ssh.open_sftp()
    local = {}
    for name in staged:
        dest = os.path.join(workdir, "sms.db" if name == "sms.db" else name)
        sftp.get("/tmp/probe_%s" % name, dest)
    ssh.exec_command("rm -f /tmp/probe_sms.db /tmp/probe_sms.db-wal /tmp/probe_sms.db-shm", timeout=30)
    sftp.close()
    ssh.close()
    local = {name: os.path.join(workdir, name) for name in staged}
    print("快照文件：%s" % {k: os.path.getsize(v) for k, v in local.items()})
    return local["sms.db"]


def msdate(value):
    """和 core/src/MSValueReader.m 的 MSDateFromNumericValue() 同一套假设，按顺序试。
    实测这台 iOS 12 的 message.date 是「纳秒 @ 2001-01-01」。"""
    if value is None:
        return None
    import datetime
    hypotheses = [(1e9, 978307200), (1.0, 978307200), (1e3, 0), (1.0, 0), (1e6, 978307200), (1e9, 0)]
    try:
        raw = float(value)
    except (TypeError, ValueError):
        return "date=%r(无法解析)" % (value,)
    for divisor, epoch in hypotheses:
        seconds = raw / divisor + epoch
        if 946684800 <= seconds <= 4102444800:
            stamp = datetime.datetime.fromtimestamp(seconds, datetime.timezone.utc).astimezone()
            unit = {1e9: "ns", 1e6: "us", 1e3: "ms", 1.0: "s"}[divisor]
            return "%s（按 %s@%s 解析）" % (stamp.strftime("%Y-%m-%d %H:%M:%S %Z"),
                                            unit, "2001" if epoch else "1970")
    return "date=%r(不像时间戳)" % (value,)


def render(row, group=""):
    """按 core/src/MSMessage.m 的 feishuTextWithConfig() 排版。"""
    rowid, guid, text, date, from_me, service, number, name, attachments = row
    when = msdate(date)
    title = ("📤 我发出的消息 · %s" % (service or "SMS")) if from_me else ("📩 新消息 · %s" % (service or "SMS"))
    if from_me:
        sender = "📤 我发出 → %s" % (number or "未知号码")
    elif name and name != number:
        sender = "👤 %s (%s)" % (name, number or "未知号码")
    else:
        sender = "👤 %s" % (number or "未知号码")
    lines = [title, sender]
    if group:
        lines.append("👥 会话：%s" % group)
    lines.append("🕒 %s" % (when[:19] if when and when[4].isdigit() else "未知时间"))
    lines.append("💬 %s" % (text if text is not None else "(正文为空，可能在 attributedBody 里)"))
    if attachments:
        lines.append("📎 附件 %s 个" % attachments)
    lines.append("ℹ️ sms.db #%s · poll" % rowid)
    return "\n".join(lines)


def post(url, body):
    import json
    import urllib.error
    import urllib.request
    payload = {"msg_type": "text", "content": {"text": body}}
    request = urllib.request.Request(url, data=json.dumps(payload).encode("utf-8"),
                                     headers={"Content-Type": "application/json; charset=utf-8"},
                                     method="POST")
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            return response.read().decode("utf-8", "replace")
    except urllib.error.URLError as exc:
        return "请求失败：%s" % exc


def probe(db_path, limit):
    conn = sqlite3.connect(db_path)
    cur = conn.cursor()
    tables = [r[0] for r in cur.execute(
        "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name")]
    print("表：%s" % ", ".join(tables))
    cols = {}
    for t in ("message", "handle", "chat", "chat_message_join", "person"):
        if t in tables:
            cols[t] = [r[1] for r in cur.execute("PRAGMA table_info(%s)" % t)]
            print("%-17s 列: %s" % (t, ", ".join(cols[t])))
    try:
        total, biggest = cur.execute("SELECT COUNT(*), MAX(ROWID) FROM message").fetchone()
        print("message 行数=%s 最大 ROWID=%s" % (total, biggest))
    except sqlite3.Error as exc:
        print("读不到 message 表：%s" % exc)
        return

    rows = None
    for index, sql in enumerate(MESSAGE_SQLS):
        try:
            rows = cur.execute(sql, (0, limit)).fetchall()
            print("\nSQL 变体 #%d 可用，取到最后 %d 条" % (index, len(rows)))
            break
        except sqlite3.Error as exc:
            print("\nSQL 变体 #%d 失败：%s" % (index, exc))
    if rows is None:
        return

    pushed = None
    for row in rows:
        rowid, guid, text, date, from_me, service, number, name, attachments = row
        when = msdate(date)
        group = ""
        for gindex, gsql in enumerate(GROUP_SQLS):
            try:
                got = cur.execute(gsql, (rowid,)).fetchone()
                group = got[0] if got else ""
                if gindex == 0:
                    break
            except sqlite3.Error:
                continue
        print("-" * 62)
        print("ROWID=%s  %s  来源=%s  service=%s  from_me=%s  附件=%s"
              % (rowid, when, "自己" if from_me else "对方", service, from_me, attachments))
        print("   [date 原值] %r" % (date,))
        print("地址=%s  备注名=%s  群=%s  guid=%s" % (number, name or "-", group or "-", (guid or "")[:24]))
        print("正文=%r" % (text,))
        try:
            extra = cur.execute(
                "SELECT length(attributedBody), length(text), cache_has_attachments, subject, "
                "group_title, service_center, type, is_system_message, date_read "
                "FROM message WHERE ROWID=?", (rowid,)).fetchone()
            print("   [原始列] attributedBody长度=%s text长度=%s cache_has_att=%s subject=%r "
                  "group_title=%r service_center=%r type=%s system=%s date_read=%s" % extra)
        except sqlite3.Error as exc:
            print("   [原始列] 读取失败：%s" % exc)
        pushed = render(row, group)
    conn.close()
    return pushed


def main():
    parser = argparse.ArgumentParser(description="本地验证 sms.db 读取")
    parser.add_argument("-n", type=int, default=3, help="显示最近几条，默认 3")
    parser.add_argument("--push", action="store_true",
                        help="把读到的消息按插件的排版推一条到飞书，做端到端验证")
    parser.add_argument("--url", default="https://open.feishu.cn/open-apis/bot/v2/hook/7c72c2d4-92dd-4727-980c-864d98091f74")
    parser.add_argument("--keep", action="store_true", help="保留本地快照")
    args = parser.parse_args()

    workdir = tempfile.mkdtemp(prefix="msgsender-smsdb-")
    try:
        db = snapshot(workdir)
        pushed = probe(db, args.n)
        if args.push:
            if pushed:
                print("\n-- 插件会推出去的内容 --\n%s\n" % pushed)
                print("飞书响应：%s" % post(args.url, pushed))
            else:
                print("没读到消息，跳过推送")
    finally:
        if args.keep:
            print("\n快照留在 %s" % workdir)
        else:
            shutil.rmtree(workdir, ignore_errors=True)
            print("\n本地快照已删除")


if __name__ == "__main__":
    sys.exit(main())
