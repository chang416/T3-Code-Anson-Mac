# t3-update-watch（官方更新提醒本機服務）

搭配 T3 Code Anson 版左欄的「官方更新提醒」使用。只會檢查 GitHub 上 `pingdotgg/t3code` 是否推出新的官方正式版並顯示摘要，**不會自動覆寫或自動更新你的自編版**。

## 啟動方式

```bash
python3 tools/t3-update-watch/watch.py
```

預設監聽 `http://127.0.0.1:27462`：
- `POST /check`：觸發檢查（3 小時內重開 App 會重用快取，加 `?force=1` 強制重查）
- `GET /status`：查詢目前檢查狀態與結果

## 常用環境變數（選用）

| 變數 | 說明 | 預設值 |
| --- | --- | --- |
| `T3_WATCH_PORT` | 監聽埠號 | `27462` |
| `T3_WATCH_REPO` | 本機 T3 Code 儲存庫路徑（用來讀取基底版本 tag） | 此腳本所屬儲存庫根目錄 |
| `T3_WATCH_STATE` | 快取與 `base-version` 存放目錄 | `~/.local/share/t3-update-watch` |
| `T3_WATCH_BASE` | 手動指定目前基底版本（例如 `v0.1.13`） | 讀取 `base-version` 或 git tag |
| `OPENCODE_BIN` | 本機 OpenCode 執行檔路徑（用來產生繁中摘要，未安裝會改顯示官方標題） | 自動從 `PATH` 尋找 |
| `T3_WATCH_MODEL` | 優先用來寫摘要的模型 | `opencode/deepseek-v4.1-flash-free` |
