<div align="center">

<img src="site/assets/icon.png" width="112" alt="MailSift app icon">

# MailSift

**Open source · Local · Semantic search**

A Gmail app for your Mac that finds mail by meaning.

[**Download**](https://github.com/t42ji2ji/mailsift/releases/latest) · [Website](https://mailsift.dorara.app) · [中文](README.zh-TW.md)

</div>

## Features

**Search by meaning.** Describe what you're looking for ("the invoice from the Kyoto hotel") and MailSift finds it, even when the mail uses other words or another language. An on-device model (EmbeddingGemma 2 on Core ML) is combined with keyword search. Search works while indexing is still running, newest mail first.

**Your mailbox, faster.** Inbox, Flagged, Archive, Trash and Spam, grouped by date. Keyboard on the list: `j`/`k` to move, `e` archive, `#` trash, `s` flag, `u` read/unread, `r`/`R` reply, `f` forward. Write and send in MailSift; a sent message can be taken back for a few seconds.

**New mail as it arrives.** MailSift stays connected to Gmail and keeps running with its window closed. Notifications follow your categories: newsletters, promotions and dev mail stay quiet unless you turn them on. If you like, your own Claude Code can sum up each one in a line, in your language.

**Sorted by topic.** Every message is labelled on your Mac by what it's for: work, people, transactions, notifications, dev, newsletters, promotions. Pick a topic above the list to see only that kind of mail. Reorder or hide topics, or add your own with a one-line description, in Settings.

**Works with the AI you already use.** Press ⌘J to ask your local [Claude Code](https://code.claude.com/docs/en/setup) or [Codex](https://developers.openai.com/codex/cli) about your mail, using your own login. No extra API key. It searches and reads through MailSift, and can only *propose* changes: you get a list with a checkbox and a reason for each message, untick what to keep, then confirm. It can also start a reply draft for the open message; you send it, the assistant never does. Conversations are kept, so you can pick up an earlier one from the history.

**For your own agents.** In Settings, copy the setup for Claude Code or Codex and paste it into a conversation: the agent connects MailSift itself and learns what its tools are for. The app bundles a `mailsift` command-line tool with an MCP server:

```sh
/Applications/MailSift.app/Contents/Helpers/mailsift mcp      # MCP server on stdio
/Applications/MailSift.app/Contents/Helpers/mailsift search "flight change" --json
```

## Install

Download the `.dmg` from [Releases](https://github.com/t42ji2ji/mailsift/releases/latest) and drag MailSift into Applications. Requires macOS 15+ on Apple Silicon and a Gmail or Google Workspace account. The interface is in English or Traditional Chinese and follows macOS; switch it in Settings.

Sign in with Google in your browser; a Workspace admin may have to allow MailSift first. On first launch MailSift can bring over the Gmail messages Apple Mail already downloaded, which needs **Full Disk Access** (System Settings › Privacy & Security); without it, everything is downloaded from Gmail. The search model is about 570 MB.

## Privacy

Your mail is stored, indexed and searched on your Mac, and your Google login is kept in the macOS Keychain. MailSift has no server: it talks to Gmail directly. Apart from that it goes online only to download the search model from Hugging Face; to fetch sender pictures; when you use the AI panel: then the messages the agent reads go to Anthropic or OpenAI through your own Claude Code or Codex; and, for accounts where you turn on notification summaries (off by default), to send new mail to Anthropic through your own Claude Code, leaving out verification codes and sign-in alerts. A sender's picture is looked up once and kept on your Mac: a hash of the address goes to Gravatar, the sender's domain to DNS for its BIMI logo, and the sender's own website is asked for its icon. Turning off remote content in Settings stops these lookups.

## Build from source

Requires Xcode 16 command line tools.

```sh
./build.sh        # builds build/MailSift.app
swift test
```

To sign in, create an OAuth client of type “Desktop app” in Google Cloud and save it as `Resources/google-client.json`: `{"client_id": "…", "client_secret": "…"}`.

Replace the signing identities in `build.sh` and `release.sh` with your own.

## License

GPL-3.0. `Sources/EmbedKit` is adapted from [FluidUse](https://github.com/FluidInference/FluidUse) (Apache 2.0, see `Sources/EmbedKit/NOTICE.md`). Claude and OpenAI marks are from Simple Icons (CC0) and are trademarks of their owners.
