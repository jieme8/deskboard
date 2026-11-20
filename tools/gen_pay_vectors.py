#!/usr/bin/env python3
# 金钱计数器金标准向量生成器：独立实现节假日计薪口径，与 ObjC payclock 对账。
# 用法：python3 tools/gen_pay_vectors.py  → 重写 mock/pay_vectors.json
# 口径：计薪日 = 周一~五 ∪ 调休班（假日落在工作日照薪，落在周末不计）；
#       日薪 = 月薪 / 当月计薪天数；totalEarned = 已过去计薪天数 × 日薪 + todayEarned。
import json
from datetime import date, datetime, timedelta
from pathlib import Path

SALARY = 13045.0
DAY_START, BREAK_START, BREAK_END, DAY_END = 30600, 39600, 41400, 61200
EFFECTIVE = 28800

# 国务院办公厅通知逐字核对（2026：2025-11-04；2027：国办发明电〔2026〕10号）
BLOCKS = {
    2026: [("元旦", "2026-01-01", "2026-01-03"), ("春节", "2026-02-15", "2026-02-23"),
           ("清明节", "2026-04-04", "2026-04-06"), ("劳动节", "2026-05-01", "2026-05-05"),
           ("端午节", "2026-06-19", "2026-06-21"), ("中秋节", "2026-09-25", "2026-09-27"),
           ("国庆节", "2026-10-01", "2026-10-07")],
    2027: [("元旦", "2027-01-01", "2027-01-03"), ("春节", "2027-02-05", "2027-02-13"),
           ("清明节", "2027-04-03", "2027-04-05"), ("劳动节", "2027-05-01", "2027-05-05"),
           ("端午节", "2027-06-09", "2027-06-09"), ("中秋节", "2027-09-15", "2027-09-15"),
           ("国庆节", "2027-10-01", "2027-10-07")],
}
SWAPS = {
    2026: ["2026-01-04", "2026-02-14", "2026-02-28", "2026-05-09", "2026-09-20", "2026-10-10"],
    2027: ["2027-01-31", "2027-02-14", "2027-05-08", "2027-09-26", "2027-10-09"],
}

def holiday_map(year):
    out = {}
    for i, (_, a, b) in enumerate(BLOCKS[year]):
        cur, end = date.fromisoformat(a), date.fromisoformat(b)
        while cur <= end:
            out[cur] = i
            cur += timedelta(days=1)
    return out

def dim(y, m):
    return (date(y + (m == 12), m % 12 + 1, 1) - timedelta(days=1)).day

def compute(now, use_cal):
    y, m, day = now.year, now.month, now.day
    sod = now.hour * 3600 + now.minute * 60 + now.second
    hmap = holiday_map(y) if use_cal and y in BLOCKS else {}
    swaps = {date.fromisoformat(s) for s in SWAPS.get(y, [])} if use_cal else set()

    def flags(dt):
        h, sw, wd = dt in hmap, dt in swaps, dt.weekday() < 5
        return h, sw, (sw or (wd and not h)), (wd or sw)  # 假日, 调休, 出勤, 计薪

    h, sw, work, paid = flags(now.date())
    tw = dn = tp = pdn = hd = 0
    for dd in range(1, dim(y, m) + 1):
        hh, ss, aa, pp = flags(date(y, m, dd))
        if aa:
            tw += 1
            if dd < day: dn += 1
        if pp:
            tp += 1
            if dd < day: pdn += 1
        if hh and dd < day: hd += 1
    ytw = ydn = 0
    for mm in range(1, 13):
        for dd in range(1, dim(y, mm) + 1):
            if flags(date(y, mm, dd))[2]:
                ytw += 1
                if mm < m or (mm == m and dd < day): ydn += 1
    tw, tp, ytw = max(tw, 1), max(tp, 1), max(ytw, 1)
    daily = SALARY / tp

    if h: phase = 5
    elif not work: phase = 0
    elif sod < DAY_START: phase = 1
    elif sod < BREAK_START: phase = 2
    elif sod < BREAK_END: phase = 3
    elif sod < DAY_END: phase = 2
    else: phase = 4

    accrues = paid and (work or h)
    if not accrues or sod <= DAY_START: elapsed = 0.0
    elif sod >= DAY_END: elapsed = float(EFFECTIVE)
    elif sod < BREAK_START: elapsed = float(sod - DAY_START)
    elif sod < BREAK_END: elapsed = float(BREAK_START - DAY_START)
    else: elapsed = float(sod - DAY_START - (BREAK_END - BREAK_START))
    elapsed = min(max(elapsed, 0.0), float(EFFECTIVE))
    progress = elapsed / EFFECTIVE
    today = daily * progress
    total = pdn * daily + today
    paused = phase == 3 or (h and BREAK_START <= sod < BREAK_END)
    per = daily / EFFECTIVE if (not paused and 0 < elapsed < EFFECTIVE) else 0.0
    return {
        "now": now.strftime("%Y-%m-%d %H:%M:%S"),
        "calendar": "builtin" if use_cal else "none",
        "total_workdays": tw, "workdays_done": dn,
        "workday_index": dn + 1 if work else 0,
        "is_workday": work, "is_holiday": h, "is_swap_workday": sw,
        "holiday_index": hmap.get(now.date(), -1) if h else -1,
        "total_paid_days": tp, "paid_days_done": pdn, "holidays_done": hd,
        "year_total_workdays": ytw, "year_workdays_done": ydn,
        "year_workday_index": ydn + 1 if work else ydn,
        "daily_pay": daily, "hourly_pay": daily / 8.0,
        "elapsed_seconds": elapsed, "remaining_seconds": float(EFFECTIVE) - elapsed,
        "today_earned": today, "total_earned": total, "year_earned": (m - 1) * SALARY + total,
        "today_progress": progress, "month_progress": total / SALARY,
        "per_second": per, "paused": paused, "phase": phase,
    }

TIMES = [
    # 历史口径（none）：11 月无假日，与旧向量逐值一致
    ("2026-11-18 07:00:00", False), ("2026-11-18 08:29:59", False), ("2026-11-18 08:30:00", False),
    ("2026-11-18 10:00:00", False), ("2026-11-18 11:00:00", False), ("2026-11-18 11:15:00", False),
    ("2026-11-18 11:30:00", False), ("2026-11-18 16:59:59", False), ("2026-11-18 17:00:00", False),
    ("2026-11-18 18:10:00", False), ("2026-11-21 12:00:00", False),
    # 内置日历：无假日月份与历史口径一致
    ("2026-11-18 10:00:00", True),
    # 国庆：假日逐秒/假日午休/周末假日不计/假日收尾/假后首日/调休周六/调休周日
    ("2026-10-01 09:00:00", True), ("2026-10-01 11:15:00", True), ("2026-10-03 12:00:00", True),
    ("2026-10-07 16:59:59", True), ("2026-10-08 08:30:00", True), ("2026-10-10 10:00:00", True),
    ("2026-09-20 10:00:00", True),
    # 春节：工作日假日/周日假日/节前调休周六；端午；年末
    ("2026-02-17 10:00:00", True), ("2026-02-15 10:00:00", True), ("2026-02-14 10:00:00", True),
    ("2026-06-19 10:00:00", True), ("2026-12-31 23:59:59", True),
    # 跨年：2027 元旦/假后周一/调休周日/除夕/春节收尾周六/单日端午/国庆调休
    ("2027-01-01 00:00:00", True), ("2027-01-01 10:00:00", True), ("2027-01-04 08:30:00", True),
    ("2027-01-31 10:00:00", True), ("2027-02-05 10:00:00", True), ("2027-02-13 16:00:00", True),
    ("2027-06-09 12:00:00", True), ("2027-10-09 10:00:00", True),
    # 闰年：2028 无内置官方表，none 口径（2/29 周二，2 月 21 个计薪日）
    ("2028-02-29 10:00:00", False),
]

def main():
    # 生成前自检：调休全周末、锚点齐全（与 ObjC 硬校验独立实现）
    for y in BLOCKS:
        hm = holiday_map(y)
        for s in SWAPS[y]:
            assert date.fromisoformat(s).weekday() >= 5, f"{s} 调休不在周末"
            assert date.fromisoformat(s) not in hm, f"{s} 调休与假日重叠"
        for a in [f"{y}-01-01", f"{y}-05-01", f"{y}-10-01", f"{y}-10-02", f"{y}-10-03"]:
            assert date.fromisoformat(a) in hm, f"{a} 缺锚点"
    vectors = [compute(datetime.strptime(t, "%Y-%m-%d %H:%M:%S"), cal) for t, cal in TIMES]
    out = Path(__file__).resolve().parent.parent / "mock" / "pay_vectors.json"
    out.write_text(json.dumps({"salary": SALARY, "vectors": vectors}, ensure_ascii=False, indent=2) + "\n")
    print(f"写入 {out}：{len(vectors)} 个向量")

if __name__ == "__main__":
    main()
