"""Tests for scripts/roster. They use a temporary folder and no real accounts."""
import importlib.machinery, importlib.util, io, json, os, sys, tempfile, time, unittest
from contextlib import redirect_stdout
from unittest import mock

sys.dont_write_bytecode = True
PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scripts", "roster")
loader = importlib.machinery.SourceFileLoader("roster", PATH)
roster = importlib.util.module_from_spec(importlib.util.spec_from_loader("roster", loader))
loader.exec_module(roster)

LIMIT = {"type": "assistant", "isApiErrorMessage": True, "error": "rate_limit", "message": {"content": []}}
REPLY = {"type": "assistant", "message": {"content": [{"type": "text", "text": "hi"}]}}
ASK = {"type": "user", "message": {"content": "go"}}


class Base(unittest.TestCase):
    def setUp(self):
        t = tempfile.TemporaryDirectory(); self.addCleanup(t.cleanup); self.dir = t.name
        for k, v in {"HOME": t.name, "SUPPORT": t.name + "/support", "NAMES": t.name + "/state/accounts.json",
                     "USAGE": t.name + "/state/usage"}.items():
            p = mock.patch.object(roster, k, v); p.start(); self.addCleanup(p.stop)
        roster.save(["home", "work"])
        now = int(time.time()); self.home, self.work = now + 200000, now + 400000
        roster.record("home", {"seven_day": (10, self.home)})
        roster.record("work", {"seven_day": (10, self.work)})

    def percent(self, name): return roster.read_usage(name)["seven_day"]["percent"]

    def line(self, name, key, resets=None, pct=20):
        d = {"session_id": "s1"}
        if resets: d["rate_limits"] = {"seven_day": {"used_percentage": pct, "resets_at": resets}}
        with mock.patch.object(sys, "stdin", io.StringIO(json.dumps(d))), redirect_stdout(io.StringIO()) as out:
            roster.statusline(name, key)
        return out.getvalue().split()[0]


class Usage(Base):
    def test_stale_number_does_not_lower_usage(self):
        roster.record("home", {"seven_day": (40, self.home)}); roster.record("home", {"seven_day": (30, self.home)})
        self.assertEqual(self.percent("home"), 40)

    def test_new_window_replaces_old(self):
        roster.record("home", {"seven_day": (1, self.home + 604800)}); self.assertEqual(self.percent("home"), 1)

    def test_direct_check_wins(self):
        roster.record("home", {"seven_day": (2, self.home)}, exact=True); self.assertEqual(self.percent("home"), 2)


class WhichAccount(Base):
    def test_follows_login_and_back(self):
        self.assertEqual(self.line("home", "7", self.home), "home")
        self.assertEqual(self.line("home", "7", self.work, 33), "work")
        self.assertEqual((self.percent("work"), self.percent("home")), (33, 20))
        self.assertEqual(self.line("home", "7"), "work")
        self.assertEqual(self.line("home", "8"), "home")
        self.assertEqual(self.line("home", "7", self.home, 21), "home")

    def test_own_new_week_is_still_own(self):
        self.assertEqual(self.line("home", "7", self.home + 604800, 1), "home")


class Sessions(Base):
    def transcript(self, *rows, sid="abc"):
        cwd = os.path.join(self.dir, "proj"); os.makedirs(cwd, exist_ok=True)
        d = self.dir + "/.claude/projects/" + roster.re.sub(r"[^A-Za-z0-9]", "-", cwd); os.makedirs(d, exist_ok=True)
        with open(f"{d}/{sid}.jsonl", "w") as f:
            for r in rows: f.write(json.dumps({"cwd": cwd, "entrypoint": "cli", **r}) + "\n")
        return f"{d}/{sid}.jsonl", cwd

    def test_limit(self):
        for rows, want in (([ASK, LIMIT], True), ([ASK, LIMIT, ASK, REPLY], False), ([LIMIT, ASK], False),
                           ([REPLY, dict(LIMIT, isSidechain=True)], False), ([dict(LIMIT, error="server_error")], False)):
            self.assertEqual(roster.hit_limit(self.transcript(*rows)[0]), want)

    def test_terminal_session_listed(self):
        _, cwd = self.transcript(ASK, REPLY, {"type": "ai-title", "aiTitle": "My title"})
        self.assertEqual([s[1:] for s in roster.sessions()], [("My title", cwd, "abc")])

    def test_automated_runs_hidden(self):
        self.transcript(dict(ASK, entrypoint="sdk-cli")); self.assertEqual(roster.sessions(), [])


class Accounts(Base):
    def test_bad_input_refused(self):
        for name, token in (("a b", "x"), ("ok", "sk-ant-oat-short"), ("a;b", "sk-ant-oat" + "a" * 90)):
            with self.assertRaises(SystemExit): roster.store(name, token)

    def test_credentials_not_inherited(self):
        with mock.patch.dict(os.environ, {"CLAUDE_CODE_OAUTH_TOKEN": "x", "ANTHROPIC_API_KEY": "y", "KEEP": "z"}):
            env = roster.clean_env()
        self.assertEqual((env.get("KEEP"), "CLAUDE_CODE_OAUTH_TOKEN" in env, "ANTHROPIC_API_KEY" in env), ("z", False, False))


if __name__ == "__main__":
    unittest.main()
