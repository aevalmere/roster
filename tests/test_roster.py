"""Tests for scripts/roster. They use a temporary folder and no real accounts."""
import importlib.machinery, importlib.util, io, json, os, re, shutil, sys, tempfile, time, unittest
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
                     "USAGE": t.name + "/state/usage", "OTHERS": t.name + "/state/others.json"}.items():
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


class Limits(Base):
    WINDOWS = {"five_hour": {"utilization": 0.34, "resetsAt": 5}, "seven_day": {"utilization": 0.38, "resetsAt": 9}}
    SCOPE = {"utilization": 0.5, "resets_at": 9}

    def test_fable_is_found_either_way(self):
        for scopes in ({"others": {roster.FABLE: self.SCOPE}}, {"claimed": {"usage_scope": roster.FABLE, **self.SCOPE}, "others": {}}):
            got = roster.limits_in({"unifiedWindows": self.WINDOWS, "usageScopes": scopes})
            self.assertEqual(got, {"five_hour": (34, 5), "seven_day": (38, 9), "fable": (50, 9)})

    def test_other_or_missing_scopes_are_ignored(self):
        for scopes in (None, {}, {"others": {"abc": self.SCOPE}}, {"claimed": {"usage_scope": "abc", **self.SCOPE}}):
            self.assertNotIn("fable", roster.limits_in({"unifiedWindows": self.WINDOWS, "usageScopes": scopes}))
        self.assertEqual(roster.limits_in({}), {})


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

    def test_only_changed_sessions_are_read_again(self):
        path, cwd = self.transcript(ASK, {"type": "ai-title", "aiTitle": "One"})
        self.assertEqual(roster.sessions()[0][1], "One")
        with mock.patch.object(roster, "ends", side_effect=AssertionError("read again")):
            self.assertEqual(roster.sessions()[0][1], "One")
        with open(path, "a") as f: f.write(json.dumps({"type": "ai-title", "aiTitle": "Two"}) + "\n")
        self.assertEqual(roster.sessions()[0][1], "Two")
        os.remove(path); self.assertEqual(roster.sessions(), [])

    def test_damaged_list_is_rebuilt(self):
        self.transcript(ASK, {"type": "ai-title", "aiTitle": "One"})
        for bad in ("{", "[]"):
            with open(self.dir + "/state/sessions.json", "w") as f: f.write(bad)
            self.assertEqual(roster.sessions()[0][1], "One")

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



class OtherTools(Base):
    """File formats as written by Codex 0.180, Gemini CLI 0.74 and Copilot CLI 1.0.129."""
    def setUp(self):
        super().setUp()
        self.proj = os.path.join(self.dir, "proj"); os.makedirs(self.proj)
        roster.save_others({"cx": {"tool": "codex"}, "gm": {"tool": "gemini"}, "cp": {"tool": "copilot"}})

    def put(self, name, path, *rows):
        p = os.path.join(roster.home_of(name, roster.others()[name]), path); os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f: f.write("".join((r if isinstance(r, str) else json.dumps(r)) + "\n" for r in rows))

    def found(self): return [(s["account"], s["id"], s["title"], s["cwd"]) for s in roster.other_sessions()]

    def test_codex(self):
        now = int(time.time())
        def limits(pct): return {"type": "event_msg", "timestamp": "2026-01-02T03:04:05.000Z", "payload": {"type": "token_count", "rate_limits": {
            "primary": {"used_percent": pct, "window_minutes": 300, "resets_at": now + 900},
            "secondary": {"used_percent": 7, "window_minutes": 10080, "resets_at": now + 90000}}}}
        meta = {"id": "c1", "cwd": self.proj, "timestamp": "2026-01-02T03:04:05.000Z", "source": "cli"}
        said = {"type": "event_msg", "payload": {"type": "item_completed", "item": {"type": "UserMessage", "content": [{"type": "text", "text": "Fix  it"}]}}}
        self.put("cx", "sessions/2026/01/02/rollout-a.jsonl", {"type": "session_meta", "payload": meta}, said, limits(10), limits(33))
        self.put("cx", "sessions/2026/01/02/rollout-b.jsonl", {"type": "session_meta", "payload": {**meta, "id": "c2", "source": {"subagent": "review"}}})
        self.assertEqual(self.found(), [("cx", "c1", "Fix it", self.proj)])
        u = roster.all_usage()["cx"]
        self.assertEqual((u["five_hour"]["percent"], u["seven_day"]["percent"], u["checked"]), (33, 7, 1767323045))

    def test_gemini(self):
        self.put("gm", ".gemini/tmp/proj/.project_root", self.proj)
        self.put("gm", ".gemini/tmp/proj/chats/session-x.jsonl", {"sessionId": "g1", "kind": "main", "startTime": "2026-01-02T03:04:05.000Z"},
                 {"type": "user", "content": [{"text": "<session_context>"}]}, {"type": "user", "content": [{"text": "Hello"}]})
        self.assertEqual(self.found(), [("gm", "g1", "Hello", self.proj)])

    def test_copilot(self):
        self.put("cp", "session-state/p1/workspace.yaml", "id: p1", f"cwd: {self.proj}", 'name: "Say: hi"', "created_at: 2026-01-02T03:04:05.000Z")
        self.put("cp", "session-state/p1/events.jsonl", {})
        self.assertEqual(self.found(), [("cp", "p1", "Say: hi", self.proj)])

    def test_broken_files_are_skipped(self):
        self.put("cx", "sessions/2026/01/02/rollout-a.jsonl", "not json", [1], {"type": "session_meta", "payload": None})
        self.put("gm", ".gemini/tmp/proj/chats/session-x.jsonl", "")
        self.put("cp", "session-state/p1/workspace.yaml", "???")
        self.assertEqual(self.found(), [])

    def test_each_account_has_its_own_folder(self):
        with mock.patch.dict(os.environ, {"GITHUB_TOKEN": "x", "COPILOT_HOME": "/other"}):
            a, b = (roster.other_env(n, {"tool": "copilot"}) for n in ("a", "b"))
        self.assertNotEqual(a["COPILOT_HOME"], b["COPILOT_HOME"]); self.assertNotIn("GITHUB_TOKEN", a)
        self.assertNotIn("COPILOT_HOME", roster.other_env("a", {"tool": "copilot", "existing": True}) if "COPILOT_HOME" not in os.environ else {})

    def add(self, name, tool, code=0):
        with mock.patch.object(roster, "find", lambda p: "/x/" + p), redirect_stdout(io.StringIO()), \
                mock.patch.object(roster.subprocess, "run", return_value=mock.Mock(returncode=code)):
            roster.add_other(name, tool)

    def test_one_account_only(self):
        self.add("free", "freebuff")
        with self.assertRaises(SystemExit): self.add("second", "freebuff")
        self.add("cx2", "codex"); self.assertIn("cx2", roster.others())

    def test_failed_sign_in_and_used_names(self):
        for name, tool, code in (("new", "codex", 1), ("home", "codex", 0), ("cx", "gemini", 0)):
            with self.assertRaises(SystemExit): self.add(name, tool, code)
        self.assertNotIn("new", roster.others())


class Chats(unittest.TestCase):
    def setUp(self):
        self.dir = os.path.realpath(tempfile.mkdtemp()); self.addCleanup(shutil.rmtree, self.dir)
        for k, v in (("CHATS", self.dir + "/chats"), ("NAMES", self.dir + "/accounts.json")):
            p = mock.patch.object(roster, k, v); p.start(); self.addCleanup(p.stop)

    def started(self, *a, **k):
        with mock.patch.object(roster, "launch") as go, mock.patch.object(roster, "running", return_value=k.get("running", [])), \
                mock.patch.object(roster, "sessions", return_value=k.get("sessions", [])): roster.chat(*a)
        return go.call_args

    def test_new_and_resumed(self):
        a = self.started("me", self.dir, "-", "-", "-", "-"); self.assertEqual(a.args[1], self.dir)
        self.assertIn("stream-json", a.args[2]); self.assertNotIn("--resume", a.args[2]); self.assertNotIn("--model", a.args[2])
        a = self.started("me", "/gone", "s1", "opus", "max", "plan", sessions=[(0, "t", self.dir, "s1")])
        self.assertEqual(a.args[1], self.dir)  # The conversation's own folder wins.
        self.assertEqual(a.args[2][-8:], ["--model", "opus", "--effort", "max", "--permission-mode", "plan", "--resume", "s1"])

    def test_never_opened_twice(self):
        with self.assertRaises(SystemExit): self.started("me", self.dir, "s1", "-", "-", "-", running=[{"id": "s1", "inClaudeApp": False}])

    def test_only_our_own_chats_are_listed(self):
        proj = self.dir + "/p"; os.makedirs(proj)
        folder = self.dir + "/" + re.sub(r"[^A-Za-z0-9]", "-", proj); os.makedirs(folder); paths = {}
        for sid, entry in (("ours", "sdk-cli"), ("script", "sdk-cli"), ("term", "cli")):
            paths[sid] = f"{folder}/{sid}.jsonl"
            with open(paths[sid], "w") as f: f.write(json.dumps({"type": "user", "entrypoint": entry, "cwd": proj, "message": {"content": "Hi " + sid}}) + "\n")
        self.assertEqual(set(roster.cached_sessions(paths)), {"term"})
        roster.note_chat("ours"); self.assertEqual(set(roster.cached_sessions(paths)), {"term", "ours"})


if __name__ == "__main__":
    unittest.main()
