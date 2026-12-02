import sys, os, json, subprocess
sys.path.insert(0, os.path.dirname(__file__))
from mcp_client import MCP
BIN = os.path.expanduser("~/.local/share/agy-tools/mac-pilot/bin/mac-pilot")
res = []
def check(name, cond, detail=""):
    res.append((name, bool(cond))); print(("PASS " if cond else "FAIL ") + name, "|", str(detail)[:300])
m = MCP([BIN])
tl = m.req("tools/list")["tools"]
bad = [(t["name"], k) for t in tl for k, v in t["inputSchema"]["properties"].items() if isinstance(v.get("type"), list) or (v.get("type") == "array" and "items" not in v)]
check("schema: no union types / arrays have items", not bad, bad)
size = len(json.dumps(tl, ensure_ascii=False)); check("schema size < 12KB", size < 12000, size)
lite = MCP([BIN, "--lite"]); n = len(lite.req("tools/list")["tools"]); lite.close(); check("lite profile = 8 tools", n == 8, n)
# negation guard (pure logic via Calculator-free path): use TextEdit don't-save sheet
m.call("app", action="launch", app="TextEdit")
d = m.call("dialog", action="inspect", app="TextEdit", timeout=1)
if d["ok"]: m.call("dialog", action="click", app="TextEdit", button="cancel")
m.call("menu", app="TextEdit", path="檔案 > 新增")
m.call("type_text", app="TextEdit", text="dirty")
r = m.call("batch", steps=[{"tool": "hotkey", "args": {"keys": "cmd+w", "app": "TextEdit"}},
                           {"tool": "wait_for", "args": {"dialog": True, "app": "TextEdit", "timeout": 3}},
                           {"tool": "dialog", "args": {"action": "inspect", "app": "TextEdit"}}])
check("batch 3 steps ok", r["ok"] and r["steps_run"] == 3, {k: r.get(k) for k in ("steps_run", "reason")})
btns = r["results"][2].get("lines", [])
print("close-sheet buttons:", [l for l in btns if "Button" in l])
r2 = m.call("click", text="Save", app="TextEdit", ocr_fallback=False)
check("'Save' must not hit 'Don't Save'/'不儲存'", r2["_isError"] or "不" not in json.dumps(r2.get("match", {}), ensure_ascii=False), r2.get("reason") or r2.get("match"))
r = m.call("dialog", action="click", app="TextEdit", button="cancel"); check("cancel close-prompt keeps doc", r["ok"] and r.get("dialog_closed"), r.get("button"))
r = m.call("batch", steps=[{"tool": "hotkey", "args": {"keys": "cmd+w", "app": "TextEdit"}}, {"tool": "hotkey", "args": {"keys": "escape"}}])
check("batch stops when dialog appears", not r["ok"] and "dialog appeared" in r["reason"], r.get("reason"))
r = m.call("click", text="刪除", app="TextEdit", ocr_fallback=False); check("discard via 刪除", r["ok"], r.get("reason") or r.get("match"))
r = m.call("wait_for", element="不存在XYZ", app="TextEdit", timeout=0.5); check("wait_for alias element→text, clean timeout", r["_isError"] and r["conditions"] == ["element~不存在XYZ"], r.get("conditions"))
r = m.call("click", element="e123456", foo=1); check("next_call + ignored_args", "next_call" in r and r.get("ignored_args") == ["foo"], {k: r.get(k) for k in ("next_call", "ignored_args")})
r = m.call("window", action="focus", app="NoSuchApp"); check("not running → next_call launch", r.get("next_call", {}).get("tool") == "app", r.get("next_call"))
m.call("app", action="quit", app="TextEdit", timeout=3)
r = m.call("wait_for", app="TextEdit", text="檔案", timeout=1)
check("wait_for named app not running → no fallback to other apps", r["_isError"] and r.get("last_state", {}).get("app") == "not running yet", r.get("last_state"))
# System Settings: labels for unlabeled popups/switches, no row/cell dupes, no 0x0
m.call("app", action="launch", app="System Settings")
m.call("click", text="外觀", app="System Settings", ocr_fallback=False)
m.call("wait_for", text="反白顏色", app="System Settings", timeout=4)
r = m.call("observe", app="System Settings", coords=True)
L = r["_lines"][1:]
check("no 0x0 elements", not [l for l in L if "0x0)" in l], [l for l in L if "0x0)" in l][:3])
check("row/cell duplicates removed", not any(l.split()[1] in ("Row", "Cell") and '"外觀"' in l for l in L), [l for l in L if '"外觀"' in l])
pop = [l for l in L if "PopUpButton" in l]
check("popup gets sibling label", pop and all('""' not in l for l in pop), pop)
print("lines:", len(L), "chars:", sum(len(l) for l in L))
r2 = m.call("observe", app="System Settings"); print("default (no coords) chars:", sum(len(l) for l in r2["_lines"]))
m.close()
print(f"\n{sum(ok for _, ok in res)}/{len(res)} passed")
