import sys, os, json, base64
sys.path.insert(0, os.path.dirname(__file__))
from mcp_client import MCP
BIN = os.path.expanduser("~/.local/share/agy-tools/mac-pilot/bin/mac-pilot")
m = MCP([BIN])
res = []
def check(name, cond, detail=""):
    res.append((name, bool(cond))); print(("PASS " if cond else "FAIL ") + name, "|", str(detail)[:300])
tl = m.req("tools/list")["tools"]
check("tools/list 14 tools", len(tl) == 14, [t["name"] for t in tl])
r = m.call("app", action="launch", app="計算機"); check("launch calculator", r["ok"] and r["frontmost"], r)
r = m.call("window", action="minimize", app="Calculator"); check("minimize", r["ok"], r)
r = m.call("window", action="list", app="Calculator"); check("list shows MINIMIZED", any("MINIMIZED" in l for l in r["_lines"]), r["_lines"])
r = m.call("app", action="activate", app="Finder"); check("switch to Finder", r["ok"], r.get("steps"))
r = m.call("app", action="activate", app="Calculator"); check("activate restores minimized + frontmost", r["ok"] and r["frontmost"], r)
r = m.call("window", action="list", app="Calculator"); check("no longer minimized", not any("MINIMIZED" in l for l in r["_lines"]), r["_lines"])
r = m.call("observe", app="Calculator"); ids = {l.split()[2].strip('"'): l.split()[0] for l in r["_lines"][1:] if " Button " in l}
check("observe w/o image", r["ok"] and not r["_images"] and len(ids) >= 20, f'{r["element_count"]} elems, {r["_wall"]}s')
m.call("click", element=ids["全部清除"])
for k in ["1", "2"]: m.call("click", element=ids[k])
r = m.call("click", text="乘", app="Calculator"); check("click by text (AX)", r["ok"] and r["matched_by"] == "accessibility", r)
r = m.call("click", element=ids["3"]); check("click by id", r["ok"] and r["method"] == "AXPress", r)
r = m.call("click", element=ids["等於"])
r = m.call("observe", app="Calculator", interactive_only=False); disp = [l for l in r["_lines"] if "StaticText" in l]
check("12×3 = 36 shown (AX)", any('"36"' in l for l in disp), disp)
r = m.call("observe", app="Calculator", ax=False, ocr=True); o = [l for l in r["_lines"] if l.startswith("t")]
check("OCR finds 36", any('"36"' in l for l in o), o[:8])
r = m.call("observe", app="Calculator", ax=False, screenshot=True)
img = r["_images"][0]; raw = base64.b64decode(img["data"])
open(os.path.join(os.path.dirname(__file__), "calc_grid.jpg"), "wb").write(raw)
check("grid screenshot ≤1280", r["ok"] and r["screenshot"]["image_px"]["w"] <= 1280, r["screenshot"])
# mouse coordinate click via OCR id / coords: press 7 via real mouse
b7 = [l for l in m.call("observe", app="Calculator", coords=True)["_lines"] if '"7"' in l][0]
import re; x, y, w, h = map(int, re.search(r"@\((\d+),(\d+) (\d+)x(\d+)\)", b7).groups())
m.call("click", element=ids["全部清除"])
r = m.call("click", x=x + w // 2, y=y + h // 2, app="Calculator"); check("click by coordinates (mouse)", r["ok"] and r["method"] == "mouse-event" and r["hit"]["app"] == "計算機", r)
r = m.call("hotkey", keys=["shift+8", "2", "return"], app="Calculator")  # 7*2=14 via keyboard
r = m.call("wait_for", app="Calculator", element="14", timeout=3); check("hotkey math + wait_for element", r["ok"], r)
r = m.call("click", text="6", app="Calculator", button="right"); check("right click", r["ok"] and r["method"] == "mouse-event", r.get("method"))
m.call("hotkey", keys="escape", app="Calculator")
r = m.call("window", action="move", app="Calculator", x=300, y=200); check("window move verified", r["ok"], r.get("frame_after"))
r = m.call("menu", app="Calculator", action="list"); check("menu list", r["ok"] and len(r["_lines"]) >= 5, r["_lines"])
r = m.call("menu", app="Calculator", path="顯示方式 > 科學"); check("menu click 科學型", r["ok"], r)
r = m.call("wait_for", app="Calculator", element="sin", timeout=3); check("scientific mode appeared", r["ok"], r.get("match"))
r = m.call("menu", app="Calculator", path="顯示方式 > 基本"); check("menu back to 基本型", r["ok"], r)
r = m.call("wait_for", app="Calculator", element="sin", gone=True, timeout=3); check("wait_for gone", r["ok"], r)
r = m.call("app", action="hide", app="Calculator"); check("hide", r["ok"], r)
r = m.call("app", action="activate", app="Calculator"); check("unhide via activate", r["ok"] and r["frontmost"], r.get("steps"))
r = m.call("click", element="e99999"); check("bad id → clear failure", r["_isError"] and "unknown element" in r["reason"], r["reason"])
r = m.call("click", text="不存在的按鈕XYZ", app="Calculator", ocr_fallback=False); check("missing text → clear failure", r["_isError"], r["reason"])
w0 = m.call("window", action="list", app="Calculator")["_lines"][0]
import re as _re; wx, wy, ww, wh = map(int, _re.search(r"@\((\d+),(\d+) (\d+)x(\d+)\)", w0).groups())
r = m.call("click", x=wx + 145, y=wy + 14, to_x=wx + 345, to_y=wy + 114, app="Calculator")
w1 = m.call("window", action="list", app="Calculator")["_lines"][0]
check("drag window by title bar", r["ok"] and r["action"] == "drag" and w0 != w1, (w0, w1))
r = m.call("wait_for", app="Calculator", ocr_text="AC", timeout=5); check("wait_for ocr_text", r["ok"], r.get("match"))
r = m.call("click", text="AC", app="Calculator", ocr_fallback=True, prefer="mouse"); check("click text→element", r["ok"], r.get("matched_by"))
r = m.call("app", action="quit", app="Calculator"); check("quit", r["ok"] and r["terminated"], r)
m.close()
print(f"\n{sum(ok for _, ok in res)}/{len(res)} passed")
