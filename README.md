# Roster

A Mac app for managing your own Claude Code accounts and sessions, such as work and personal, in one window.

> **Unofficial.** Roster is an independent project. It is not made by, affiliated with or endorsed by Anthropic. "Claude" is Anthropic's trademark.

![Roster showing two accounts and three open sessions, with sample data](docs/screenshot.png)

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/aevalmere/roster/main/install.sh | bash
```

This downloads the latest release, checks it and puts Roster in your `~/Applications` folder. Run it again to update.

You need:

- macOS 14 or later, on Apple silicon or Intel
- [Claude Code](https://claude.com/claude-code) and a paid Claude plan
- Apple's Command Line Tools (the installer offers them if they are missing)

## Use it

1. Click **Add Account**, name it and approve it in your browser.
2. Pick an account, then open a session or start a new one with `Command N`.
3. Use the account menu at the top right to move a session to a different account.

What you get:

- A full Claude Code terminal inside the app, with several sessions open at once
- Every session in one list, including ones started in Terminal or the Claude app
- 5-hour and weekly usage for each account
- Notifications when Claude finishes or needs an answer
- Your open sessions waiting for you after you quit

## Your data

- Login tokens come from `claude setup-token` and are kept in your Mac's Keychain. Roster hands them only to Claude Code.
- Roster has no server, analytics or tracking.
- It reads your sessions in `~/.claude` and keeps account names, usage percentages and session IDs in `~/.local/share/roster`.
- **Check Now** sends one tiny message with that account, because limits only arrive with a reply. It never runs by itself, except when you switch without restarting and that account's limits aren't known yet.

## Before you use it

Only add accounts that belong to you. You are responsible for following [Anthropic's terms](https://code.claude.com/docs/en/legal-and-compliance), which include rules about how logins may be used. Roster is not meant for sharing accounts or getting around plan limits.

## Known limits

- The app is not notarized by Apple. The install command works as is, but if you download the zip in a browser, macOS will block it the first time.
- Switching accounts restarts Claude Code, which stops background tasks. **Switch without restarting** uses Claude Code's own `/login` instead.
- It relies on files Claude Code keeps on your Mac, so a Claude Code update could break parts of it. Last tested with 2.1.358.
- Custom `CLAUDE_CONFIG_DIR` folders are not supported.

## Remove it

Remove your accounts in the app first, which deletes their saved tokens. Then quit Roster and run:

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
