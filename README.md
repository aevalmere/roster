# Roster

A Mac app for managing your own AI coding accounts and sessions, such as work and personal, in one window. Works with Claude Code, Codex, Gemini CLI, GitHub Copilot, Antigravity and Freebuff.

> **Unofficial.** Roster is an independent project. It is not made by, affiliated with or endorsed by Anthropic, OpenAI, Google, GitHub or Freebuff. Their names are their trademarks.

![Roster showing two accounts and three open sessions, with sample data](docs/screenshot.png)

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
2. Pick an account, then open a session or start a new one with `Command N`.
3. For Claude, use the account menu at the top right to move a session to a different account.

What you get:

- Each tool in a full terminal inside the app, with several sessions open at once
- Your past sessions in a list
- Usage limits, for Claude and Codex
- Notifications when Claude finishes or needs an answer
- Your open sessions waiting for you after you quit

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
- **Check Now** sends one tiny message with that account, because limits only arrive with a reply. It never runs by itself, except when you switch without restarting and that account's limits aren't known yet.

## Before you use it

Only add accounts that belong to you. You are responsible for following [Anthropic's terms](https://code.claude.com/docs/en/legal-and-compliance), which include rules about how logins may be used, and the terms of any other tool you add. Roster is not meant for sharing accounts or getting around plan limits.

## Known limits

- The app is not notarized by Apple. The install command works as is, but if you download the zip in a browser, macOS will block it the first time.
- Switching accounts restarts Claude Code, which stops background tasks. **Switch without restarting** uses Claude Code's own `/login` instead.
- It relies on files Claude Code keeps on your Mac, so a Claude Code update could break parts of it. Last tested with 2.1.358. The same goes for the other tools.
- If you set your own Claude Code status line, Roster keeps it. Usage then updates only when you click **Check Now**, and account labels do not follow `/login`.
- Custom `CLAUDE_CONFIG_DIR` folders are not supported.
- Codex keeps its own small background service running after you close a session.

## Remove it

Remove your accounts in the app first, which deletes their saved tokens. Then quit Roster and run this, which also deletes the sign-ins and history of your Codex, Gemini CLI and Copilot accounts in Roster:

```bash
rm -rf ~/Applications/Roster.app ~/.local/share/roster
```

## Build it yourself

```bash
git clone https://github.com/aevalmere/roster.git && cd roster && ./build.sh && open dist/Roster.app
```

Run the tests with `/usr/bin/python3 tests/test_roster.py`.

## License

[MIT](LICENSE). The built-in terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), also MIT. Built with help from Claude.
