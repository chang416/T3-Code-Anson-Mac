import sys, os, time
sys.path.insert(0, os.path.dirname(__file__))
from mcp_client import MCP
BIN = os.path.expanduser("~/.local/share/agy-tools/mac-pilot/bin/mac-pilot")
OUT = sys.argv[1]
m = MCP([BIN]); res = []
def check(name, cond, detail=""):
    res.append((name, bool(cond))); print(("PASS " if cond else "FAIL ") + name, "|", str(detail)[:400])
was_running = m.call("app", action="list")
r = m.call("clipboard", action="set", text="使用者原本的剪貼簿"); check("clipboard set", r["ok"] and r["verified"], r)
r = m.call("app", action="launch", app="TextEdit"); check("launch TextEdit", r["ok"], r)
d = m.call("dialog", action="inspect", app="TextEdit", timeout=2)
if d["ok"]:
    print("startup dialog:", d.get("title"), d.get("file_panel"), d["_lines"][:12])
    r = m.call("dialog", action="click", app="TextEdit", button="新增文件"); check("startup open-panel → 新增文件", r["ok"], r)
else:
    r = m.call("menu", app="TextEdit", path="檔案 > 新增"); check("menu 檔案>新增", r["ok"], r)
r = m.call("wait_for", app="TextEdit", window="未命名", timeout=5); check("wait_for new window", r["ok"], r.get("window"))
r = m.call("menu", app="TextEdit", path="格式 > 製作純文字"); check("menu 格式>製作純文字", r["ok"], r)
m.call("wait_for", app="TextEdit", dialog=True, timeout=1)
r = m.call("observe", app="TextEdit"); ta = [l for l in r["_lines"] if "TextArea" in l]
check("observe finds text area", ta, ta)
tid = ta[0].split()[0]
r = m.call("type_text", element=tid, text="你好，這是 mac-pilot 繁體中文輸入測試。", press_enter=True)
check("type_text 繁中 (paste) verified", r["ok"] and r["method"] == "clipboard-paste" and r["verified"] is True, r)
r = m.call("clipboard", action="get"); check("clipboard restored", r["text"] == "使用者原本的剪貼簿", r["text"])
r = m.call("type_text", text="ASCII line typed by keys", app="TextEdit", press_enter=True); check("type_text ascii", r["ok"], {k: r.get(k) for k in ("method", "verified", "input_source", "reason")})
r = m.call("hotkey", keys="cmd+a", app="TextEdit"); r = m.call("hotkey", keys="right", app="TextEdit")
lines = "\n".join(f"line {i}" for i in range(80))
r = m.call("type_text", element=tid, text=lines, method="paste"); check("paste 80 lines", r["ok"], r.get("verified"))
r = m.call("scroll", element=tid, direction="up", amount=30); check("scroll up moved", r["ok"] and r.get("moved") is True, {k: r.get(k) for k in ("scroll_before", "scroll_after", "moved")})
r = m.call("scroll", element=tid, direction="down", amount=10); check("scroll down moved", r["ok"] and r.get("moved") is True, {k: r.get(k) for k in ("scroll_before", "scroll_after")})
r = m.call("menu", app="TextEdit", path="檔案 > 儲存"); check("menu 檔案>儲存…", r["ok"], r)
r = m.call("wait_for", app="TextEdit", dialog=True, timeout=5); check("wait_for save dialog", r["ok"], r.get("dialog"))
r = m.call("dialog", action="inspect", app="TextEdit"); check("dialog inspect = save panel", r.get("file_panel") == "save", {k: r.get(k) for k in ("kind", "title", "file_panel", "filename", "default_button", "cancel_button")})
r2 = m.call("click", text="Save", app="TextEdit", ocr_fallback=False, prefer="mouse")
check("'Save' does not hit filename field (saveAsNameTextField)", r2["_isError"] or "TextField" not in str(r2.get("match", r2.get("role", ""))), r2.get("reason") or r2.get("match"))
cb = [l for l in r["_lines"] if "CheckBox" in l]
print("checkboxes:", cb)
if cb:
    cid = cb[0].split()[0]
    before = "val=\"1\"" in cb[0]
    r = m.call("set_value", element=cid, value=not before); check("set_value checkbox toggle verified", r["ok"], r)
    r = m.call("set_value", element=cid, value=before); check("set_value checkbox restore", r["ok"], r.get("value_after"))
r = m.call("dialog", action="save_as", app="TextEdit", path=OUT); check("dialog save_as (⌘⇧G path + name + save)", r["ok"] and r.get("file_exists"), r)
time.sleep(0.5)
txt = open(OUT, encoding="utf-8").read() if os.path.exists(OUT) else ""
check("saved file contains 繁中", "你好，這是 mac-pilot 繁體中文輸入測試。" in txt and "line 79" in txt, txt[:80])
r = m.call("window", action="close", app="TextEdit", title=os.path.basename(OUT)); check("window close (saved doc)", r["ok"], r)
r = m.call("app", action="quit", app="TextEdit", timeout=5)
if not r["ok"]:
    check("quit blocked by unsaved prompt → reported fast", r["_wall"] < 4 and "dialog" in r["reason"], r["reason"])
    for _ in range(4):
        d = m.call("dialog", action="click", app="TextEdit", button="刪除")
        if not d["ok"]: d = m.call("dialog", action="click", app="TextEdit", button="don't save")
        if not d["ok"]: break
    r = m.call("wait_for", app_running="TextEdit", gone=True, timeout=5)
check("quit TextEdit", r["ok"], r)
m.close()
print(f"\n{sum(ok for _, ok in res)}/{len(res)} passed")
