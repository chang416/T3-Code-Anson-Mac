# T3 Code（Anson 自編版）

本儲存庫是 [pingdotgg/t3code](https://github.com/pingdotgg/t3code) 的繁體中文客製化版本，專為日常中文工作流、Antigravity 多帳號額度管理、語音輸入與長對話閱讀體驗調整。

## 基底版本

- **上游基準**：官方 `v0.1.14-nightly.20261201.5550`（commit `eca5cb0c0`）
- **套件鎖定與結構**：與官方工作區完全對齊，公開版不含任何個人設定與憑證。

## 主要改動一覽

### 1. 台灣繁體中文與翻譯自動化
- 介面預設將繁體中文系統語系對應至 `zh`（顯示「中文（繁體）」）。
- 新增 [`scripts/anson/zhtw.py`](../scripts/anson/zhtw.py) 與 `zh-TW-overrides.*.json`：升級官方新版時直接套用官方簡體 `zh.json`，透過 OpenCC 轉為台灣用語並疊加自訂翻譯（內建防呆，偵測到已是繁體時拒絕重複轉換）。

### 2. 左欄、閱讀與對話介面調校
- **Claude 風格左欄**：頂部直式選單（開新對話、搜尋、新增專案、PR／議題／用量），底部帳號設定列與專案區段標題精簡樣式。
- **固定提問錨點與緊湊輸入框**：送出問題後固定停在自己的提問位置，不因工具輸出或串流自動跳到底部；縮小輸入框預設高度，並修正輸入框與底部工具列重疊問題。
- **Claude 風格平面表格**：只留橫線、調整中文欄寬下限避免擠成直條。
- **自動折疊結尾來源清單**：回答結尾的「依據／來源／Sources」達 3 筆以上自動收入折疊區塊（`<details>`），不淹沒正文。
- **任務清單面板**：輸入框上方固定顯示代理的待辦清單（`ComposerTaskChecklist`），並自動替無頭 Claude Code 開啟 `CLAUDE_CODE_ENABLE_TODO_TOOLS=1`。
- **側問與「帶回主線」**：選取回答文字可直接點「側問」開啟右側側聊並預填引用；側聊分頁右上角提供「帶回主線」按鈕，將最新完成的側聊回覆引用回主對話輸入框。
- **本機路徑直接插入**：桌面端且對話位於主環境時，拖入或選取非圖片檔案直接插入本機檔案路徑，不受上傳大小上限限制；遠端環境則維持一般上傳。
- **長對話整理提示**：當上下文使用量超過 70%（或未知上限時超過 150k tokens），在輸入框上方顯示「整理對話」提示，一鍵送出 `/compact`；關閉後同一對話不再打擾。
- **白話繁中錯誤層**：常見錯誤（Google 帳號驗證、思考簽章失效、爆額度、502/503/504 伺服器忙碌、SQLite 鎖定、內容過大、磁碟權限不足、網路中斷、登入過期）優先顯示「發生什麼事＋下一步」，原文收在次要文字。

### 3. Antigravity 多帳號額度與穩定性
- **CLI 額度探測與全域排隊**：以官方 `agy -p /usage --output-format json` 查詢各帳號額度，並透過全域號誌排隊（一次執行一支 `agy`）避免冷啟動搶佔 CPU；讀不到本機憑證檔時不中斷查詢。
- **選模型左欄額度燈號＋一鍵換號**：在模型選擇器左欄顯示綠／橘／紅燈號（懸停看各視窗剩餘百分比）；爆額度橫幅會自動尋找同驅動且「該模型所屬額度池」剩餘最多的其他帳號，提供「改用 ○○ 繼續」一鍵接續對話。
- **502／503／504 自動續跑一次**：遇到 Google 暫時性閘道錯誤時，沿用官方自動 `continue` 機制每輪自動接續一次。

### 4. 語音輸入與超長 MCP 工具輸出保護
- **Gemini Live 即時語音轉文字**：支援透過本機 `127.0.0.1:27461`（[`scripts/gemini-stt-server.py`](../scripts/gemini-stt-server.py)）進行即時串流預覽與結束後修字，錄音上限放寬至 60 分鐘，並加上連線逾時與緩衝上限保護。
- **超長 MCP 輸出自動落檔**：超過上限（預設 32 KB，可用 `T3CODE_MCP_TOOL_OUTPUT_SPILL_BYTES` 調整）的 MCP 工具輸出改存暫存檔，只回傳頭尾預覽與檔案路徑，避免塞爆模型上下文。
- **官方更新提醒**：左欄支援向本機 `127.0.0.1:27462`（[`tools/t3-update-watch/watch.py`](../tools/t3-update-watch/watch.py)）查詢官方正式版更新並顯示繁中摘要（含 10 分鐘快取與逾時冷卻，未啟動服務時靜默隱藏）。

## 建置方式（macOS Apple Silicon）

### 事前準備
- Node.js `26.13.1` 與 `pnpm` `12.14.0`（請參考根目錄 `package.json` 的 `engines` 與 `packageManager`）
- 安裝依賴：
  ```bash
  pnpm install
  ```

### 型別檢查與測試
由於單體倉庫較大，整包同時執行 `pnpm run typecheck` 在記憶體較小的機器上可能觸發 OOM，建議分套件執行：
```bash
(cd packages/shared && pnpm exec effect-tsgo tsrs --noEmit)
(cd packages/contracts && pnpm exec effect-tsgo tsrs --noEmit)
(cd packages/client-runtime && pnpm exec effect-tsgo tsrs --noEmit)
(cd apps/server && pnpm exec effect-tsgo tsrs --noEmit)
(cd apps/web && pnpm exec effect-tsgo tsrs --noEmit)
(cd apps/desktop && pnpm exec effect-tsgo tsrs --noEmit)
pnpm run i18n:check
```

### 打包 macOS 桌面 App
```bash
node scripts/build-desktop-artifact.ts \
  --platform mac --target dir --arch arm64 \
  --output-dir "$HOME/.local/share/t3-build/out"
```
若有自己的 Apple Developer 開發憑證，可接著簽章並驗證（若無憑證可略過或改用 `--sign -`）：
```bash
codesign --force --deep --sign "<你的簽章名稱>" \
  "$HOME/.local/share/t3-build/out/mac-arm64/T3 Code (Beta).app"
codesign --verify --deep --strict \
  "$HOME/.local/share/t3-build/out/mac-arm64/T3 Code (Beta).app"
```
完成後可用 [`tools/install-macos.sh`](../tools/install-macos.sh) 安全備份舊版並安裝至 `/Applications`。

## 隨附工具（`tools/` 與 `scripts/`）

詳細說明與安裝步驟請見 [`tools/README.md`](../tools/README.md)：
- **`tools/mac-pilot/`**：Swift 原生 macOS 桌面操控 MCP 伺服器（`./build.sh` 即可編譯，不含預編譯二進位檔）。
- **`tools/t3-update-watch/`**：官方更新提醒本機服務（只提醒、不自動覆寫）。
- **`tools/install-macos.sh`**：macOS 自編版安全安裝與舊版備份腳本。
- **`scripts/gemini-stt-server.py`**：Gemini Live 即時語音轉文字與修字服務（使用環境變數 `GEMINI_API_KEY`／`GEMINI_API_KEYS`）。
- **`scripts/anson/`**：官方簡體語系轉台灣繁體與自訂覆寫工具。
