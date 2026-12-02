#!/usr/bin/env python3
"""自編版 T3 Code 的「官方更新提醒」本機服務（只提醒，不自動更新）。

T3 Code 左欄元件 SidebarOfficialUpdateNotice 會在開啟時呼叫 POST /check：
  1. 讀取自編版的基底版本（依序看環境變數 T3_WATCH_BASE、base-version 檔、或 repo 的最近 git tag）
  2. 查詢 GitHub 上 pingdotgg/t3code 的官方正式版（不含 nightly 測試版）
  3. 有新版時，可選擇交給本機 OpenCode 免費模型把英文更新說明整理成繁體中文重點；
     若本機未裝 OpenCode 或摘要失敗，會直接列出官方版本標題。
GET /status 回傳目前狀態，預設只監聽 127.0.0.1:27462。

環境變數（皆為選用）：
  T3_WATCH_PORT        監聽埠號（預設 27462）
  T3_WATCH_REPO        本機 T3 Code 原始碼路徑（預設自動偵測此工具所屬 repo 根目錄）
  T3_WATCH_STATE       狀態與快取目錄（預設 ~/.local/share/t3-update-watch）
  T3_WATCH_BASE        手動覆寫目前基底版本（例：v0.1.13，常用於測試）
  OPENCODE_BIN         OpenCode 執行檔路徑（預設從 PATH 或 /opt/homebrew/bin/opencode 尋找）
  T3_WATCH_MODEL       優先用來寫摘要的模型（預設 opencode/deepseek-v4.1-flash-free）
"""
import json
import os
import pathlib
import re
import shutil
import subprocess
import tempfile
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = "127.0.0.1"
PORT = int(os.environ.get("T3_WATCH_PORT", "27462"))
HOME = os.path.expanduser("~")
DEFAULT_REPO = str(pathlib.Path(__file__).resolve().parents[2])
REPO = os.environ.get("T3_WATCH_REPO", DEFAULT_REPO)
STATE_DIR = os.environ.get("T3_WATCH_STATE", os.path.join(HOME, ".local", "share", "t3-update-watch"))
BASE_FILE = os.path.join(STATE_DIR, "base-version")
CACHE = os.path.join(STATE_DIR, "status.json")
OPENCODE = os.environ.get("OPENCODE_BIN") or shutil.which("opencode") or "/opt/homebrew/bin/opencode"
PREFERRED_MODEL = os.environ.get("T3_WATCH_MODEL", "opencode/deepseek-v4.1-flash-free")
RECHECK_SECONDS = 3 * 3600  # 三小時內重開 App 直接沿用上次結果
REBUILD_HINT = "如需升級，請將自訂提交重新套用（rebase / cherry-pick）到官方新版並重新建置。"

lock = threading.Lock()
status = {"state": "idle"}


def log(msg: str) -> None:
    print(time.strftime("%m-%d %H:%M:%S"), msg, flush=True)


def save() -> None:
    os.makedirs(STATE_DIR, exist_ok=True)
    tmp = CACHE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(status, f, ensure_ascii=False)
    os.replace(tmp, CACHE)


def version_tuple(tag: str | None) -> tuple[int, int, int]:
    m = re.match(r"v?(\d+)\.(\d+)\.(\d+)", tag or "")
    return tuple(int(x) for x in m.groups()) if m else (0, 0, 0)


def base_version() -> str:
    if os.environ.get("T3_WATCH_BASE"):
        return os.environ["T3_WATCH_BASE"]
    if os.path.exists(BASE_FILE):
        with open(BASE_FILE, encoding="utf-8") as f:
            v = f.read().strip()
        if v:
            return v
    if REPO and os.path.isdir(REPO):
        try:
            out = subprocess.run(
                ["git", "-C", REPO, "describe", "--tags", "--abbrev=0"],
                capture_output=True,
                text=True,
                timeout=10,
            )
            if out.returncode == 0 and out.stdout.strip():
                return out.stdout.strip()
        except Exception:
            pass
    return "v0.0.0"


def fetch_releases() -> list[dict]:
    req = urllib.request.Request(
        "https://api.github.com/repos/pingdotgg/t3code/releases?per_page=60",
        headers={"Accept": "application/vnd.github+json", "User-Agent": "t3-update-watch"},
    )
    with urllib.request.urlopen(req, timeout=20) as r:
        data = json.load(r)
    return [x for x in data if not x.get("prerelease") and not x.get("draft")]


def free_models() -> list[str]:
    if not OPENCODE or not os.path.exists(OPENCODE):
        return []
    models = [PREFERRED_MODEL]
    try:
        out = subprocess.run([OPENCODE, "models"], capture_output=True, text=True, timeout=60)
        listed = [l.strip() for l in out.stdout.splitlines() if l.strip()]
        if listed and PREFERRED_MODEL not in listed:
            models = []
        models += sorted(
            [m for m in listed if "free" in m.lower() and m != PREFERRED_MODEL],
            key=lambda m: 0 if "deepseek" in m.lower() else 1,
        )
    except Exception as e:
        log(f"列模型失敗：{e!r}")
    return models


ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")


def summarize(notes_text: str) -> tuple[list[str] | None, str | None]:
    models = free_models()
    if not models:
        return None, None
    prompt = (
        "以下是 T3 Code（一個 AI 寫程式工具的桌面 App）官方新版本的更新說明（英文）。"
        "請用臺灣繁體中文寫成給非技術讀者看的重點，最多 8 點，每點一行、以「・」開頭、不超過 40 字；"
        "只寫說明裡真的有的內容，不要猜、不要加開場白或結語、不要使用任何工具。\n\n" + notes_text[:12000]
    )
    work = tempfile.mkdtemp(prefix="t3-update-")
    try:
        for model in models:
            try:
                env = {
                    "HOME": HOME,
                    "PATH": os.environ.get("PATH", "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"),
                    "LANG": "en_US.UTF-8",
                    "OPENCODE_CONFIG_CONTENT": json.dumps(
                        {"permission": {"edit": "deny", "bash": "deny", "webfetch": "deny"}}
                    ),
                }
                out = subprocess.run(
                    [OPENCODE, "run", "-m", model, prompt],
                    stdin=subprocess.DEVNULL,
                    capture_output=True,
                    text=True,
                    timeout=120,
                    cwd=work,
                    env=env,
                )
                text = ANSI.sub("", out.stdout).strip()
                lines = [l.strip() for l in text.splitlines() if l.strip().startswith("・")]
                if out.returncode == 0 and lines:
                    return lines[:8], model
                log(f"{model} 沒給出可用摘要（rc={out.returncode}）")
            except subprocess.TimeoutExpired:
                log(f"{model} 超過 120 秒沒回應")
            except Exception as e:
                log(f"{model} 失敗：{type(e).__name__}")
    finally:
        shutil.rmtree(work, ignore_errors=True)
    return None, None


def run_check() -> None:
    global status
    base = base_version()
    with lock:
        status = {"state": "checking", "base": base, "startedAt": time.time()}
    try:
        releases = fetch_releases()
        newer = sorted(
            [r for r in releases if version_tuple(r["tag_name"]) > version_tuple(base)],
            key=lambda r: version_tuple(r["tag_name"]),
        )
        if not newer:
            result = {
                "state": "up-to-date",
                "base": base,
                "latest": releases[0]["tag_name"] if releases else base,
            }
        else:
            notes = "\n\n".join(
                f"## {r['tag_name']}\n{(r.get('body') or '').split('<details>')[0].strip()}"
                for r in newer
            )
            summary, model = summarize(notes)
            if not summary:
                summary = [
                    f"・{r['tag_name']}：{(r.get('name') or '').strip() or '（沒有標題）'}"
                    for r in newer
                ]
                model = None
            result = {
                "state": "update",
                "base": base,
                "latest": newer[-1]["tag_name"],
                "versions": [r["tag_name"] for r in newer],
                "releaseUrl": newer[-1].get("html_url"),
                "summary": summary,
                "summaryModel": model,
                "hint": REBUILD_HINT,
            }
        result["checkedAt"] = time.time()
        log(f"檢查完成：{result['state']} 基底 {base} 最新 {result.get('latest')}")
    except Exception as e:
        result = {"state": "error", "base": base, "message": str(e), "checkedAt": time.time()}
        log(f"檢查失敗：{e!r}")
    with lock:
        status = result
        save()


def maybe_check(force: bool = False) -> None:
    with lock:
        if status.get("state") == "checking":
            return
        fresh = time.time() - status.get("checkedAt", 0) < RECHECK_SECONDS
        same_base = status.get("base") == base_version()
        if fresh and same_base and not force and status.get("state") != "error":
            return
    threading.Thread(target=run_check, daemon=True).start()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code: int, obj: dict) -> None:
        body = json.dumps(obj, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Private-Network", "true")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self) -> None:
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.send_header("Access-Control-Allow-Private-Network", "true")
        self.end_headers()

    def do_GET(self) -> None:
        if self.path.startswith("/status"):
            with lock:
                return self.reply(200, status)
        self.reply(404, {"error": "not found"})

    def do_POST(self) -> None:
        if self.path.startswith("/check"):
            maybe_check(force="force=1" in self.path)
            with lock:
                return self.reply(200, status)
        self.reply(404, {"error": "not found"})


if __name__ == "__main__":
    os.makedirs(STATE_DIR, exist_ok=True)
    try:
        with open(CACHE, encoding="utf-8") as f:
            status = json.load(f)
        if status.get("state") == "checking":
            status = {"state": "idle"}
    except Exception:
        pass
    log(f"官方更新提醒服務就緒：http://{HOST}:{PORT}")
    ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
