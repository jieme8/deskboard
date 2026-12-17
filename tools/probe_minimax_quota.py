#!/usr/bin/env python3
"""只读核对：两个限额接口在**同一时刻**的口径是否一致。

remains_percent  : current_interval_used_percent  = "16%"   （已用）
                   current_interval_remaining_percent = 83    （剩余，另一接口）
usage_summary / coding_plan/remains 同属一套窗口。

用法：python3 tools/probe_minimax_quota.py
只发 GET；输出不含 token。
"""
import json
import os
import urllib.request

AUTH = os.path.expanduser(
    "~/Library/Application Support/DeskBoard/Credits/auth.json")
HOSTS = ["https://api.minimaxi.com", "https://api.minimax.chat",
         "https://api.minimax.cn"]
A = "/backend/account/token_plan/remains_percent"
B = "/v1/api/openplatform/coding_plan/remains"


def get(url, tok):
    req = urllib.request.Request(url, headers={
        "Authorization": "Bearer " + tok,
        "Accept": "application/json",
        "User-Agent": "DeskBoard/0.1 (MiniMax Credits)",
    })
    with urllib.request.urlopen(req, timeout=20) as r:
        return json.loads(r.read().decode("utf-8", "replace"))


def pct(s):
    s = str(s or "")
    return s[:-1] if s.endswith("%") else s


def main():
    with open(AUTH) as f:
        tok = json.load(f)["accessToken"]
    for host in HOSTS:
        try:
            a = get(host + A, tok)
            b = get(host + B, tok)
        except Exception as e:
            print("%-26s ERR %r" % (host, e))
            continue
        ma = (a.get("model_remains") or [{}])[0]
        mb = (b.get("model_remains") or [{}])[0]
        print("\n=== %s ===" % host)
        print("  A remains_percent   5h已用=%-4s 5h总额=%-4s 周已用=%-4s 周总额=%-4s" % (
            ma.get("current_interval_used_percent"),
            ma.get("current_interval_total_percent"),
            ma.get("current_weekly_used_percent"),
            ma.get("current_weekly_total_percent")))
        print("  B coding_plan/remains 5h剩余=%-4s 周剩余=%-4s" % (
            mb.get("current_interval_remaining_percent"),
            mb.get("current_weekly_remaining_percent")))
        u5 = pct(ma.get("current_interval_used_percent"))
        uw = pct(ma.get("current_weekly_used_percent"))
        r5 = mb.get("current_interval_remaining_percent")
        rw = mb.get("current_weekly_remaining_percent")
        if u5 and r5 is not None:
            print("  → 5h: 100-%s=%s  vs B剩余=%s  差 %s pt" % (
                u5, 100 - float(u5), r5, round(float(r5) - (100 - float(u5)), 2)))
        if uw and rw is not None:
            print("  → 周: 100-%s=%s  vs B剩余=%s  差 %s pt" % (
                uw, 100 - float(uw), rw, round(float(rw) - (100 - float(uw)), 2)))
        print("  A end_time=%s weekly_end_time=%s" % (
            ma.get("end_time"), ma.get("weekly_end_time")))


if __name__ == "__main__":
    main()
