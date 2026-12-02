# Anson 版自訂流程

- 分支 `anson-next`：以官方 nightly 為底，上面疊 Anson 版提交。升級＝把 Anson 提交 rebase／cherry-pick 到新的官方 tag。
- 翻譯：`zh.json` 不手改。升級時先取官方 `zh.json`，再跑
  `python3 scripts/anson/zhtw.py`（需要已安裝 `opencc`，例如 `pip install opencc-python-reimplemented`）
  （簡轉台灣繁體＋疊 `zh-TW-overrides.*.json`）。要改某句中文就改 overrides 檔。
- 新增介面字串：同時加進 `en.json` 與 overrides（鍵用 gt-react 雜湊，`pnpm i18n:check` 可找缺漏）。
