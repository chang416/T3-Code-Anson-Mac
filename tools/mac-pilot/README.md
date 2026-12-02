# mac-pilot

原生 Swift 的 macOS 桌面操作 MCP 伺服器（stdio），取代 peekaboo 的桌面部分。

- 執行檔：`bin/mac-pilot`（無參數＝MCP 伺服器；`call <tool> '<json>'` 直接呼叫；`tools` 列出工具）
- 重新編譯：`./build.sh`
- 驗收測試：`python3 tests/test_calc.py`、`python3 tests/test_textedit.py <存檔路徑.txt>`
- 權限：macOS 把「輔助使用／螢幕錄製」算在啟動它的 App 頭上（Antigravity、T3 Code…），不是 mac-pilot 本身。`permissions` 工具會回報是哪個 App。

## 工具（14 個）
permissions · app · window · observe · click · set_value · type_text · hotkey · scroll · menu · dialog · clipboard · wait_for · batch

精簡模式（8 個工具，給會常駐載入工具說明的宿主）：`bin/mac-pilot --lite` 或環境變數 `MAC_PILOT_PROFILE=lite`。

## 設計重點
- 三層定位：輔助使用樹（無圖片、ids e#）→ Apple Vision OCR（ids t#，深色畫面自動反相再辨識）→ ≤1280px 格線截圖（刻度＝螢幕邏輯座標）。
- 截圖三引擎互為備援，各自有逾時：`screencapture` 子行程 → ScreenCaptureKit → CGWindowListCreateImage。
- 前景切換四策略並驗證：NSRunningApplication.activate → AXFrontmost → NSWorkspace.openApplication → osascript。
- 每個結果都有 `ok`，失敗必附 `reason`（多半還有 `hint`）；AXPress 因對話框阻塞而沒回應時回 `status: sent_no_ack` 而非假失敗。
- 非 ASCII 或中文輸入法啟用時，type_text 自動改用剪貼簿貼上並還原剪貼簿。
- 動作後回傳 `state_after`（前景視窗、焦點欄位、是否跳出對話框），通常不必再 observe。
- 文字比對不會把「Save」對到「Don't Save／不儲存」；停用中的元件拒點並說明。
- 失敗時附 `next_call`（可照抄的下一步呼叫）；拼錯或混用的參數名稱會自動轉換或列在 `ignored_args`。
## 安裝與登記（MCP）

1. 先編譯（需 macOS 14+ 與 Xcode Command Line Tools）：
   ```bash
   cd tools/mac-pilot && ./build.sh
   ```
2. 登記到支援標準輸入輸出（stdio）的 MCP 宿主，例如：
   - **Claude Code**：`claude mcp add -s user mac-pilot -- /絕對路徑/tools/mac-pilot/bin/mac-pilot`
   - **Antigravity**：在 `~/.gemini/config/mcp_config.json` 的 `mcpServers` 加入 `mac-pilot`，`command` 指向 `bin/mac-pilot`（或加參數 `["--lite"]` 使用 8 工具精簡模式）。
