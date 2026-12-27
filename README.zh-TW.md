<div align="center">

<img src="site/assets/icon.png" width="112" alt="MailSift app 圖示">

# MailSift

**開源 · 本地 · 語意搜尋**

用意思找信的 Mac 版 Gmail app。

[**下載**](https://github.com/t42ji2ji/mailsift/releases/latest) · [官網](https://mailsift.dorara.app) · [English](README.md)

</div>

## 功能

**用意思搜尋。** 描述要找的信（「京都飯店的發票」），即使信裡用的是別的字、別的語言也找得到。本機模型（EmbeddingGemma 2，Core ML）加上關鍵字搜尋一起用。還沒建完索引就能搜，從最新的信開始。

**更快的信箱。** 收件匣、旗標、封存、垃圾桶、垃圾郵件，依日期分區。列表鍵盤操作：`j`／`k` 上下、`e` 封存、`#` 丟垃圾桶、`s` 旗標、`u` 已讀／未讀、`r`／`R` 回覆、`f` 轉寄。直接在 MailSift 寫信和寄信，寄出後幾秒內可以收回。

**新信即時到。** MailSift 跟 Gmail 保持連線，關掉視窗也在背景收信。通知照分類走：電子報、促銷和開發類預設不通知，可以在設定裡打開。也可以讓你自己的 Claude Code 把每封信整理成一句重點，用你的語言顯示。

**照用途分類。** 每封信都在你的 Mac 上自動標好用途：工作、關係、交易、通知、開發、電子報、促銷。點列表上方的類別就只看那一類；在設定裡可以排序、隱藏，或用一句描述加上自己的類別。

**用你已經在用的 AI。** 按 ⌘J，請 Mac 上的 [Claude Code](https://code.claude.com/docs/en/setup) 或 [Codex](https://developers.openai.com/codex/cli) 處理信件，用你自己的登入，不用另外申請 API 金鑰。它透過 MailSift 搜尋和讀信，但只能**提議**變更：每封信列出勾選框和理由，你取消不要的、再確認。它也能替打開的信起草回覆，由你寄出，它不會替你寄。對話會保留下來，可以從歷史接著聊。

**給你自己的 agent。** 在設定裡按「複製給 Claude Code」或「複製給 Codex」，貼進對話，它就會自己把 MailSift 接上並知道怎麼用。App 內附 `mailsift` 指令列工具和 MCP server：

```sh
/Applications/MailSift.app/Contents/Helpers/mailsift mcp      # stdio 上的 MCP server
/Applications/MailSift.app/Contents/Helpers/mailsift search "改機票" --json
```

## 安裝

從 [Releases](https://github.com/t42ji2ji/mailsift/releases/latest) 下載 `.dmg`，把 MailSift 拖進「應用程式」。需要 Apple Silicon、macOS 15 以上，以及 Gmail 或 Google Workspace 帳號。介面有英文和繁體中文，預設跟著 macOS，可以在設定裡切換。

用瀏覽器登入 Google 就能開始；公司的 Workspace 帳號可能要先請管理員放行。第一次開啟時可以把 Apple Mail 已經下載的 Gmail 信件搬過來，這需要**完全取用磁碟**權限（系統設定 › 隱私權與安全性）；不給的話就全部從 Gmail 下載。搜尋模型約 570 MB。

## 隱私

信件的儲存、索引和搜尋都在你的 Mac 上，Google 登入存在 macOS 鑰匙圈。MailSift 沒有伺服器，直接跟 Gmail 連線。除此之外只有四種情況會連網：從 Hugging Face 下載搜尋模型；抓寄件者大頭貼；使用 AI 側欄時，agent 讀到的信會透過你自己的 Claude Code 或 Codex 送到 Anthropic 或 OpenAI；以及替帳號打開通知摘要後（預設關閉），新信會透過你自己的 Claude Code 送到 Anthropic，驗證碼和登入通知除外。每個寄件者的大頭貼只查一次、存在你的 Mac 上：email 的雜湊值送給 Gravatar、寄件網域透過 DNS 查 BIMI logo，並向寄件者自己的網站要網站圖示。在設定裡關掉遠端內容就不再查。

## 從原始碼建置

需要 Xcode 16 command line tools。

```sh
./build.sh        # 產生 build/MailSift.app
swift test
```

要登入的話，在 Google Cloud 建一個「Desktop app」類型的 OAuth client，存成 `Resources/google-client.json`：`{"client_id": "…", "client_secret": "…"}`。

把 `build.sh` 和 `release.sh` 裡的簽章身分換成你自己的。

## 授權

GPL-3.0。`Sources/EmbedKit` 改自 [FluidUse](https://github.com/FluidInference/FluidUse)（Apache 2.0，見 `Sources/EmbedKit/NOTICE.md`）。Claude 和 OpenAI 標誌來自 Simple Icons（CC0），商標屬於各自的擁有者。
