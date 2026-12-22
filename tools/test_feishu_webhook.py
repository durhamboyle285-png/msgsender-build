#!/usr/bin/env python3
"""在电脑上先验证飞书自定义机器人 webhook 是否可用（不需要手机）。

用法：
    python3 tools/test_feishu_webhook.py
    python3 tools/test_feishu_webhook.py --card
    python3 tools/test_feishu_webhook.py --secret 你的签名密钥
    python3 tools/test_feishu_webhook.py --keyword 短信 --text "自定义内容"

只依赖标准库。签名算法与插件里的 Objective-C 实现一致：
    sign = base64( HMAC-SHA256( key = "timestamp\\n" + secret, data = "" ) )
"""

import argparse
import base64
import hashlib
import hmac
import json
import sys
import time
import urllib.error
import urllib.request

DEFAULT_URL = "https://open.feishu.cn/open-apis/bot/v2/hook/7c72c2d4-92dd-4727-980c-864d98091f74"

# Windows 控制台默认 GBK，打 emoji 会 UnicodeEncodeError
if hasattr(sys.stdout, "reconfigure"):
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass


def sign(secret: str, timestamp: int) -> str:
    string_to_sign = f"{timestamp}\n{secret}"
    digest = hmac.new(string_to_sign.encode("utf-8"), b"", hashlib.sha256).digest()
    return base64.b64encode(digest).decode("ascii")


def build_payload(args, now: float) -> dict:
    body = args.text or (
        "✅ MsgSender 自测消息\n"
        f"🕒 {time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(now))}\n"
        "💬 如果你在手机以外的电脑收到这条，说明 webhook 通了"
    )
    if args.keyword:
        body = f"{args.keyword} {body}"

    if args.card:
        payload = {
            "msg_type": "interactive",
            "card": {
                "config": {"enable_forward": True},
                "header": {
                    "title": {"tag": "plain_text", "content": "MsgSender 自测"},
                    "template": "turquoise",
                },
                "elements": [
                    {"tag": "div", "text": {"tag": "lark_md", "content": body}},
                    {"tag": "note", "elements": [{"tag": "plain_text", "content": "test_feishu_webhook.py"}]},
                ],
            },
        }
    else:
        payload = {"msg_type": "text", "content": {"text": body}}

    if args.secret:
        timestamp = int(now)
        payload["timestamp"] = str(timestamp)
        payload["sign"] = sign(args.secret, timestamp)
    return payload


def post(url: str, payload: dict, timeout: float):
    data = json.dumps(payload).encode("utf-8")
    request = urllib.request.Request(
        url,
        data=data,
        headers={"Content-Type": "application/json; charset=utf-8"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.status, response.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode("utf-8", "replace")
    except urllib.error.URLError as error:
        return 0, f"请求失败：{error.reason}"


def main() -> int:
    parser = argparse.ArgumentParser(description="测试飞书自定义机器人 webhook")
    parser.add_argument("--url", default=DEFAULT_URL, help="机器人 webhook 地址")
    parser.add_argument("--secret", default="", help="机器人安全设置里的签名校验密钥")
    parser.add_argument("--keyword", default="", help="机器人安全设置里的自定义关键词")
    parser.add_argument("--card", action="store_true", help="用卡片消息而不是纯文本")
    parser.add_argument("--text", default="", help="自定义正文")
    parser.add_argument("--timeout", type=float, default=15.0)
    args = parser.parse_args()

    now = time.time()
    payload = build_payload(args, now)
    print("== 请求 ==")
    print(json.dumps(payload, ensure_ascii=False, indent=2))

    status, text = post(args.url, payload, args.timeout)
    print(f"== 响应 (HTTP {status}) ==")
    print(text)

    if status == 0:
        return 1
    try:
        parsed = json.loads(text)
    except json.JSONDecodeError:
        print("响应不是 JSON，通常是 webhook 地址错了或者被网关拦截。")
        return 1
    code = parsed.get("code", parsed.get("StatusCode", 0))
    if code == 0:
        print("✅ 推送成功")
        return 0
    print("❌ 飞书返回错误，检查机器人安全设置（签名 / 关键词 / IP 白名单）")
    return 1


if __name__ == "__main__":
    sys.exit(main())
