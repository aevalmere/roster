# Roster

A Mac app for managing your own AI coding accounts and sessions, such as work and personal, in one window. Works with Claude Code, Codex, Gemini CLI, GitHub Copilot, Antigravity and Freebuff.

> **Unofficial.** Roster is an independent project. It is not made by, affiliated with or endorsed by Anthropic, OpenAI, Google, GitHub or Freebuff. Their names are their trademarks.

![A Claude chat in Roster, with the model, effort and Ultracode shown and usage for three accounts, using sample data](docs/screenshot.png)

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/aevalmere/roster/main/install.sh | bash
```

This downloads the latest release, checks it and puts Roster in your `~/Applications` folder. Run it again to update.

You need:

- macOS 14 or later, on Apple silicon or Intel
- At least one supported tool. For Claude, that is [Claude Code](https://claude.com/claude-code) and a paid plan. Roster can install the others for you.
- Apple's Command Line Tools (the installer offers them if they are missing)

## Use it

1. Click **Add Account**, choose the tool, name the account and sign in.
2. Press `Command N` and type. You don't need a folder; to work in a project, pick its folder below the message box.
3. For Claude, use the account menu at the top right to move a session to a different account.

What you get:

- Claude as a chat: formatted replies, steps you can fold open, and buttons for permissions, questions and plans
- The model, effort level and Ultracode always in view, and changed from the same menu
- A full terminal whenever you want one (`Shift Command T`), and for every other tool
- Up to four sessions side by side
- Usage next to every account name, for Claude and Codex: `S` is the 5-hour session limit, `W` the week, and `F` the week on Fable (Claude only)
- An overview of usage, open sessions, pins and recent work
- Folders, sections, categories, pins, your own session names and an archive
- Notifications when Claude finishes or needs an answer
- Your open sessions, and how they were split, waiting for you after you quit

Right-click a session, or use its `…` button, to rename, pin, file, categorize or archive it. These are labels inside Roster. Your conversations are never moved or changed.

| Shortcut | Does |
|---|---|
| `Command N` | New session, no folder needed |
| `Shift Command N` | New session in a folder |
| `Return` / `Shift Return` | Send / new line |
| `Escape` | Stop Claude |
| `Shift Command T` | Switch between chat and terminal |
| `Command D` | Add a pane |
| `Shift Command D` | Close the pane and keep its session open |
| `Option Command ]` or `[` | Next or previous pane |
| `Command L` | Overview |
| `Command 1` to `9` | Go to an open session |
| `Command W` | Close the session |

## What works with each tool

| Tool | Accounts | Past sessions | Usage | Move a session between accounts |
|---|---|---|---|---|
| Claude Code | Several | Yes | Yes | Yes |
| Codex | Several | Yes | Yes | No |
| Gemini CLI | Several | Yes | No | No |
| GitHub Copilot | Several | Yes | No | No |
| Antigravity | One | Last one only | No | No |
| Freebuff | One | Last one only | No | No |

- Google has moved free, Pro and Ultra accounts from Gemini CLI to Antigravity, which can only be signed in to one account at a time.
- Freebuff's [terms](https://freebuff.com/terms-of-service) allow one account per person, so Roster allows one.
- Codex, Gemini CLI and Copilot sessions were tested with a stand-in server, not with real accounts. Antigravity and Freebuff have not been run in Roster yet. Please [report problems](https://github.com/aevalmere/roster/issues).

## Your data

- Every other tool does its own sign-in. Roster gives each Codex, Gemini CLI and Copilot account its own folder in `~/.local/share/roster/homes`, and never reads their logins.
- Claude login tokens come from `claude setup-token` and are kept in your Mac's Keychain. Roster hands them only to Claude Code.
- Roster has no server, analytics or tracking.
- It reads your sessions in `~/.claude` and in those folders, and keeps account names, usage percentages, and session IDs, titles and folders in `~/.local/share/roster`.
- Sessions without a folder work in a private one in `~/.local/share/roster/scratch`. Files Claude makes there stay until you delete them.
- The chat view runs the same Claude Code program through its own [structured mode](https://code.claude.com/docs/en/headless), and counts toward your plan the same way.
- **Check Now** and **Check All** send one tiny message per Claude account, because limits only arrive with a reply. They never run by themselves, except when you switch without restarting and that account's limits aren't known yet.

## Before you use it

Only add accounts that belong to you. You are responsible for following [Anthropic's terms](https://code.claude.com/docs/en/legal-and-compliance), which include rules about how logins may be used, and the terms of any other tool you add. Roster is not meant for sharing accounts or getting around plan limits.

## Known limits

- The app is not notarized by Apple. The install command works as is, but if you download the zip in a browser, macOS will block it the first time.
- Switching accounts restarts Claude Code, which stops background tasks. In the terminal view, **Switch without restarting** uses Claude Code's own `/login` instead.
- A few commands, such as `/login` and `/config`, only work in the terminal view.
- It relies on files Claude Code keeps on your Mac, so a Claude Code update could break parts of it. Last tested with 2.1.358. The same goes for the other tools.
- If you set your own Claude Code status line, Roster keeps it. Terminal sessions then don't update usage, and their account labels do not follow `/login`.
- The Fable number updates from chats and with **Check Now**. Terminal sessions do not report it.
- Custom `CLAUDE_CONFIG_DIR` folders are not supported.
- Codex keeps its own small background service running after you close a session.

## Remove it

Remove your accounts in the app first, which deletes their saved tokens. Then quit Roster and run this, which also deletes the sign-ins and history of your Codex, Gemini CLI and Copilot accounts in Roster, **and any files made in sessions without a folder**:

```bash
rm -rf ~/Applications/Roster.app ~/.local/share/roster
```

Your folders, names and other labels are in the app's settings. Delete those with `defaults delete io.github.aevalmere.roster`.

## Build it yourself

```bash
git clone https://github.com/aevalmere/roster.git && cd roster && ./build.sh && open dist/Roster.app
```

Run the tests with `/usr/bin/python3 tests/test_roster.py`.

## License

[MIT](LICENSE). The built-in terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), also MIT. Built with help from Claude.
