# 配套工具（tools/ 與 scripts/）

本目錄收錄搭配 T3 Code Anson 版使用的非個人基礎工具（均不含個人帳號、金鑰或硬編碼個人路徑）。

## 目錄一覽

| 工具 | 位置 | 說明 | 安裝／啟動方式 |
| --- | --- | --- | --- |
| **mac-pilot** | [`tools/mac-pilot/`](./mac-pilot/README.md) | 原生 Swift 編寫的 macOS 桌面操作 MCP 伺服器，以輔助使用樹 → Apple Vision 文字辨識 → 格線截圖三層定位操控本機 App，不依賴截圖猜座標。 | `cd tools/mac-pilot && ./build.sh`，再把 `bin/mac-pilot` 登記為 MCP 伺服器 |
| **t3-update-watch** | [`tools/t3-update-watch/`](./t3-update-watch/README.md) | 搭配左欄「官方更新提醒」的本機檢查服務（監聽 `127.0.0.1:27462`），比對上游官方正式版並可選擇用 OpenCode 免費模型產生繁中摘要。 | `python3 tools/t3-update-watch/watch.py` |
| **install-macos.sh** | [`tools/install-macos.sh`](./install-macos.sh) | macOS 自編版安裝腳本：安全結束執行中的 T3 Code、自動備份舊版後覆寫至 `/Applications` 並解除隔離屬性。 | `zsh tools/install-macos.sh`（支援 `T3_BUILD_DIR`、`T3_APP_NAME`、`T3_BASE_VERSION`） |
| **gemini-stt-server.py** | [`scripts/gemini-stt-server.py`](../scripts/gemini-stt-server.py) | 搭配語音輸入「Gemini 語音轉文字」的本機服務（監聽 `127.0.0.1:27461`），透過 Gemini Live 即時串流轉錄並以 Flash Lite 修字。 | 安裝 `aiohttp`（可選 `opencc`），設定 `GEMINI_API_KEY`（或逗號分隔的 `GEMINI_API_KEYS`）後執行 `python3 scripts/gemini-stt-server.py` |
| **繁中轉換工具** | [`scripts/anson/`](../scripts/anson/README.md) | 將官方簡體 `zh.json` 透過 OpenCC 轉為台灣繁體並套用 `zh-TW-overrides.*.json` 的自動化腳本（內建防呆，不會重複轉換已轉好的繁體檔）。 | 安裝 `opencc` 後執行 `python3 scripts/anson/zhtw.py` |
