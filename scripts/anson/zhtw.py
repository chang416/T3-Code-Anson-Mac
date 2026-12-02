#!/usr/bin/env python3
"""Anson 版：把官方 zh.json（簡體）轉成台灣繁體，再疊上 Anson 版自訂字串。

用法（需要裝了 opencc 的 Python）：
  python3 scripts/anson/zhtw.py

升級官方新版時：zh.json 一律先取官方版本（git checkout --theirs / 直接用上游檔），再跑這支。
自訂字串放在 scripts/anson/zh-TW-overrides.<web|desktop>.json（鍵是 gt-react 的字串雜湊）。
"""
import json
import pathlib

import opencc

ROOT = pathlib.Path(__file__).resolve().parents[2]
TARGETS = {
    "web": ROOT / "apps/web/src/i18n/translations/zh.json",
    "desktop": ROOT / "apps/desktop/src/i18n/translations/zh.json",
}
CC = opencc.OpenCC("s2twp")
S2T = opencc.OpenCC("s2t")
# OpenCC 之後再修的詞（台灣慣用）
FIX = {
    "臺": "台", "智慧體": "代理", "智能體": "代理", "線程": "對話", "會話": "對話",
    "倉庫": "儲存庫", "提供商": "服務商", "反饋": "回饋", "屏幕": "螢幕", "賬號": "帳號",
    "賬戶": "帳戶", "客戶端": "用戶端", "配置": "設定", "批准": "核准",
}


def conv(text: str) -> str:
    out = CC.convert(text)
    for a, b in FIX.items():
        out = out.replace(a, b)
    return out


def walk(value):
    if isinstance(value, dict):
        return {k: walk(v) for k, v in value.items()}
    if isinstance(value, list):
        return [walk(v) for v in value]
    if isinstance(value, str):
        return conv(value)
    return value


def main() -> None:
    for name, path in TARGETS.items():
        data = json.loads(path.read_text(encoding="utf-8"))
        # 防呆：只能吃官方簡體檔。已轉過的繁體檔再轉一次會把「文件」改「檔案」等，多改上百行。
        strings = [v for v in data.values() if isinstance(v, str)]
        simplified = sum(1 for v in strings if S2T.convert(v) != v)
        if strings and simplified / len(strings) < 0.05:
            raise SystemExit(f"{path} 看起來已經是繁體（只有 {simplified} 條含簡體字）；請先取官方 zh.json 再執行。")
        converted = walk(data)
        overrides_path = ROOT / f"scripts/anson/zh-TW-overrides.{name}.json"
        overrides = json.loads(overrides_path.read_text(encoding="utf-8")) if overrides_path.exists() else {}
        converted.update(overrides)
        path.write_text(json.dumps(converted, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"{name}: {len(data)} 條轉繁體，疊上 {len(overrides)} 條自訂")


if __name__ == "__main__":
    main()
