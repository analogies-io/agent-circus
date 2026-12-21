"""Unit tests of the idle-handover hooks (Stop timer with asyncRewake, UserPromptSubmit killer).

Run from the repository root: python3 -m unittest tools.idle_handover.test_idle_handover -v
The idle time is shortened by the environment variable the module names.
"""

import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

from tools.idle_handover import idle_handover as ih

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SID = "11111111-2222-3333-4444-555555555555"


def assistant_line(tokens, text="done"):
    return json.dumps(
        {
            "type": "assistant",
            "message": {
                "model": "m",
                "usage": {
                    "input_tokens": tokens,
                    "cache_creation_input_tokens": 0,
                    "cache_read_input_tokens": 0,
                },
                "content": [{"type": "text", "text": text}],
            },
        }
    )


class Env(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.cfg = os.path.join(self.tmp.name, "cfg")
        self.proj = os.path.join(self.tmp.name, "proj")
        os.makedirs(self.proj)
        self.transcript = os.path.join(self.proj, SID + ".jsonl")
        self.set_tokens(ih.PREPARE_TOKENS + 1000)
        self.subdir = os.path.join(self.proj, SID, "subagents")
        os.makedirs(self.subdir)
        patcher = mock.patch.dict(
            os.environ,
            {
                "CLAUDE_CONFIG_DIR": self.cfg,
                ih.ENV_IDLE_SECONDS: "0.05",
                ih.ENV_ENTRYPOINT: ih.INTERACTIVE_ENTRYPOINT,
                ih.ENV_OWNER_PID: "4242",
            },
        )
        patcher.start()
        self.addCleanup(patcher.stop)

    def set_tokens(self, tokens):
        with open(self.transcript, "w") as f:
            f.write(assistant_line(tokens) + "\n")

    def payload(self, **extra):
        data = {
            "session_id": SID,
            "transcript_path": self.transcript,
            "hook_event_name": "Stop",
        }
        data.update(extra)
        return data

    def run_hook(self, command, data, raw=None):
        out, err = io.StringIO(), io.StringIO()
        stdin = io.StringIO(raw if raw is not None else json.dumps(data))
        rc = ih.main([command], stdin=stdin, stdout=out, stderr=err)
        return rc, out.getvalue(), err.getvalue()

    def stop(self, **extra):
        return self.run_hook("stop", self.payload(**extra))

    def user_prompt(self, text="hello"):
        return self.run_hook(
            "prompt", self.payload(prompt=text, hook_event_name="UserPromptSubmit")
        )

    def state_path(self):
        return os.path.join(self.cfg, ih.STATE_DIRNAME, SID)

    def state(self):
        with open(self.state_path()) as f:
            return json.load(f)

    def add_agent(
        self,
        name,
        finished=False,
        age=0,
        size=100,
        desc="worker",
        text="reading a file",
    ):
        meta = os.path.join(self.subdir, f"agent-{name}.meta.json")
        log = os.path.join(self.subdir, f"agent-{name}.jsonl")
        with open(meta, "w") as f:
            json.dump({"description": desc, "finished": finished}, f)
        line = json.dumps(
            {
                "type": "assistant",
                "message": {
                    "content": [
                        {"type": "text", "text": text},
                        {
                            "type": "tool_use",
                            "name": "Read",
                            "input": {"file_path": "/x"},
                        },
                    ],
                    "usage": {
                        "input_tokens": 1,
                        "cache_creation_input_tokens": 0,
                        "cache_read_input_tokens": 0,
                    },
                },
            }
        )
        with open(log, "w") as f:
            f.write(line + "\n")
            f.write(" " * max(0, size - len(line) - 2) + "\n")
        t = time.time() - age
        os.utime(log, (t, t))
        return log


class StopTests(Env):
    def test_subagent_input_is_silent(self):
        rc, out, err = self.stop(agent_id="a1")
        self.assertEqual((rc, out, err), (0, "", ""))
        self.assertFalse(os.path.exists(self.state_path()))

    def test_print_mode_and_unknown_entrypoint_arm_nothing(self):
        for value in ("sdk-cli", "sdk-py", "claude-vscode", None):
            env = dict(os.environ)
            env.pop(ih.ENV_ENTRYPOINT)
            if value:
                env[ih.ENV_ENTRYPOINT] = value
            with mock.patch.dict(os.environ, env, clear=True):
                self.assertEqual(self.stop(), (0, "", ""), value)
            self.assertFalse(os.path.exists(self.state_path()), value)

    def test_below_threshold_arms_nothing_then_arms_above(self):
        self.set_tokens(ih.PREPARE_TOKENS - 1)
        self.assertEqual(self.stop(), (0, "", ""))
        self.assertFalse(os.path.exists(os.path.join(self.cfg, ih.STATE_DIRNAME)))
        self.set_tokens(ih.PREPARE_TOKENS)
        rc, out, _err = self.stop()
        self.assertEqual(rc, 2)
        self.assertEqual(out, "")

    def test_threshold_override_for_the_live_run(self):
        self.set_tokens(5000)
        with mock.patch.dict(os.environ, {ih.ENV_PREPARE_TOKENS: "1000"}):
            self.assertEqual(self.stop()[0], 2)

    def test_expiry_without_agents_wakes_for_handover_then_silent_until_prompt(self):
        rc, out, err = self.stop()
        self.assertEqual((rc, out), (2, ""))
        self.assertEqual(err.strip(), ih.HANDOVER_WAKE.strip())
        st = self.state()
        self.assertEqual(st["phase"], ih.PHASE_DONE)
        self.assertIsNone(st.get("pid"))
        t0 = time.time()
        self.assertEqual(self.stop(), (0, "", ""))
        self.assertLess(time.time() - t0, 0.04)
        self.assertEqual(self.state()["phase"], ih.PHASE_DONE)
        self.user_prompt()
        self.assertFalse(os.path.exists(self.state_path()))
        self.assertEqual(self.stop()[0], 2)

    def test_armed_phase_is_silent(self):
        os.makedirs(os.path.dirname(self.state_path()))
        with open(self.state_path(), "w") as f:
            json.dump(
                {"phase": ih.PHASE_ARMED, "pid": 1, "start": "1", "restarts": 0}, f
            )
        self.assertEqual(self.stop(), (0, "", ""))

    def test_context_dropped_below_threshold_at_expiry_no_wake(self):
        with mock.patch(
            "time.sleep", side_effect=lambda s: self.set_tokens(ih.PREPARE_TOKENS - 5)
        ):
            rc, out, err = self.stop()
        self.assertEqual((rc, out, err), (0, "", ""))
        self.assertFalse(os.path.exists(self.state_path()))

    def test_live_agent_gives_check_wake_and_restart_with_counter(self):
        log = self.add_agent("a1", desc="Fix the thing", size=500, text="grepping")
        rc, _out, err = self.stop()
        self.assertEqual(rc, 2)
        self.assertIn("agent-a1", err)
        self.assertIn("Fix the thing", err)
        self.assertIn("500 bytes", err)
        self.assertIn("grepping", err)
        self.assertIn("last write", err)
        self.assertEqual(self.state()["phase"], ih.PHASE_CHECKED)
        self.assertEqual(self.state()["restarts"], 0)
        with open(log, "a") as f:
            f.write("x" * 300)
        rc, _out, err = self.stop()
        self.assertEqual(rc, 2)
        self.assertIn("+300 bytes", err)
        self.assertEqual(self.state()["restarts"], 1)

    def test_limit_of_restarts_gives_handover_with_agent_list_then_silence(self):
        self.add_agent("a1", desc="Looping one")
        for i in range(ih.MAX_TIMER_RESTARTS):
            rc, _out, err = self.stop()
            self.assertEqual(rc, 2)
            self.assertIn("check", err.lower())
            self.assertEqual(self.state()["phase"], ih.PHASE_CHECKED)
        rc, _out, err = self.stop()
        self.assertEqual(rc, 2)
        self.assertIn(ih.HANDOVER_WAKE.strip(), err)
        self.assertIn("Looping one", err)
        self.assertIn("agent-a1", err)
        self.assertEqual(self.state()["phase"], ih.PHASE_DONE)
        self.assertEqual(self.stop(), (0, "", ""))

    def test_unfinished_agent_with_old_transcript_still_counts_and_shows_age(self):
        self.add_agent("old", age=2000, desc="Stalled")
        rc, _out, err = self.stop()
        self.assertEqual(rc, 2)
        self.assertEqual(self.state()["phase"], ih.PHASE_CHECKED)
        self.assertIn("agent-old", err)
        self.assertIn("last write 20", err)

    def test_finished_agent_does_not_count(self):
        self.add_agent("done", finished=True)
        _rc, _out, err = self.stop()
        self.assertEqual(self.state()["phase"], ih.PHASE_DONE)
        self.assertNotIn("agent-done", err)

    def test_texts(self):
        self.assertIn("process note", ih.HANDOVER_WAKE)
        self.assertIn("no remarks", ih.HANDOVER_WAKE)
        self.assertIn("concrete event", ih.HANDOVER_WAKE)
        self.assertIn("already wrote the handover", ih.HANDOVER_WAKE)
        self.assertLess(
            ih.HANDOVER_WAKE.index("process note"),
            ih.HANDOVER_WAKE.index("2. Then write"),
        )
        for text in (ih.HANDOVER_WAKE, ih.CHECK_WAKE):
            self.assertNotIn("process-report", text)
            self.assertNotIn("propose-rule", text)
        self.assertIn("last running agent", ih.CHECK_WAKE)
        self.assertIn("at once", ih.CHECK_WAKE)
        self.assertIn("decide yourself", ih.CHECK_WAKE)

    def test_bad_stdin_and_bad_session_id(self):
        for raw in ("", "not json", "[1]", "null"):
            self.assertEqual(self.run_hook("stop", None, raw=raw), (0, "", ""))
            self.assertEqual(self.run_hook("prompt", None, raw=raw), (0, "", ""))
        for bad in ("../evil", "a/b", "..", "", "x y"):
            data = self.payload()
            data["session_id"] = bad
            self.assertEqual(self.run_hook("stop", data), (0, "", ""))
        self.assertEqual(os.listdir(self.tmp.name).count("evil"), 0)
        self.assertFalse(os.path.exists(os.path.join(self.cfg, "evil")))

    def test_symlink_under_session_id_is_replaced_not_followed(self):
        target = os.path.join(self.tmp.name, "victim")
        with open(target, "w") as f:
            f.write("keep")
        os.makedirs(os.path.dirname(self.state_path()))
        os.symlink(target, self.state_path())
        self.assertEqual(self.stop()[0], 2)
        with open(target) as f:
            self.assertEqual(f.read(), "keep")
        self.assertFalse(os.path.islink(self.state_path()))


class PromptTests(Env):
    @staticmethod
    def reap(p):
        if p.poll() is None:
            p.kill()
        p.wait()
        p.stdout.close()
        p.stderr.close()

    def spawn_timer(self, seconds="30"):
        env = dict(os.environ, **{ih.ENV_IDLE_SECONDS: seconds})
        p = subprocess.Popen(
            [
                sys.executable,
                "-I",
                "-c",
                "import sys; sys.path.append(sys.argv.pop(1)); from tools.idle_handover.idle_handover import main; sys.exit(main(['stop']))",
                REPO,
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            text=True,
        )
        p.stdin.write(json.dumps(self.payload()))
        p.stdin.close()
        for _ in range(100):
            if os.path.exists(self.state_path()):
                break
            time.sleep(0.05)
        self.addCleanup(self.reap, p)
        return p

    def test_user_message_kills_own_timer_and_clears_state(self):
        p = self.spawn_timer()
        self.assertEqual(self.state()["phase"], ih.PHASE_ARMED)
        self.assertEqual(self.state()["pid"], p.pid)
        self.assertEqual(self.user_prompt("quick question"), (0, "", ""))
        p.wait(timeout=5)
        self.assertEqual(p.returncode, -15)
        self.assertEqual(p.stderr.read(), "")
        self.assertFalse(os.path.exists(self.state_path()))

    def test_task_notification_prompt_changes_nothing(self):
        p = self.spawn_timer()
        before = self.state()
        for text in (
            "<task-notification><summary>Stop hook feedback</summary>",
            "  <task-notification>x",
            '<agent-message from="ab129d4a7a1d39fb7">\n[Subagent hand-back] The text below',
        ):
            self.assertEqual(self.user_prompt(text), (0, "", ""))
        self.assertIsNone(p.poll())
        self.assertEqual(self.state(), before)

    def test_done_phase_survives_task_notification(self):
        self.stop()
        self.assertEqual(self.state()["phase"], ih.PHASE_DONE)
        self.user_prompt("<task-notification>agent done")
        self.assertEqual(self.state()["phase"], ih.PHASE_DONE)

    def test_foreign_pid_with_other_start_time_is_not_killed(self):
        other = subprocess.Popen(["sleep", "30"])
        self.addCleanup(other.kill)
        os.makedirs(os.path.dirname(self.state_path()))
        with open(self.state_path(), "w") as f:
            json.dump(
                {
                    "phase": ih.PHASE_ARMED,
                    "pid": other.pid,
                    "start": "1",
                    "restarts": 0,
                },
                f,
            )
        self.user_prompt()
        time.sleep(0.1)
        self.assertIsNone(other.poll())
        self.assertFalse(os.path.exists(self.state_path()))

    def other_session_timer(self, owner):
        """A sleeping process and a state file of another session id, as a /clear leaves them."""
        other = subprocess.Popen(["sleep", "30"])
        self.addCleanup(other.wait)
        self.addCleanup(other.kill)
        os.makedirs(os.path.dirname(self.state_path()), exist_ok=True)
        path = os.path.join(os.path.dirname(self.state_path()), "old-session")
        with open(path, "w") as f:
            json.dump(
                {
                    "phase": ih.PHASE_ARMED,
                    "pid": other.pid,
                    "start": ih.proc_start(other.pid),
                    "restarts": 0,
                    "owner": owner,
                },
                f,
            )
        return other, path

    def test_user_message_in_a_new_session_retires_the_old_timer_of_the_same_process(
        self,
    ):
        other, path = self.other_session_timer(4242)
        self.assertEqual(self.user_prompt("after /clear"), (0, "", ""))
        other.wait(timeout=5)
        self.assertEqual(other.returncode, -15)
        self.assertFalse(os.path.exists(path))

    def test_stop_in_a_new_session_retires_the_old_timer_of_the_same_process(self):
        other, path = self.other_session_timer(4242)
        self.stop()
        other.wait(timeout=5)
        self.assertFalse(os.path.exists(path))

    def test_timer_of_another_claude_process_is_left_alone(self):
        other, path = self.other_session_timer(999)
        self.user_prompt()
        self.stop()
        time.sleep(0.1)
        self.assertIsNone(other.poll())
        self.assertTrue(os.path.exists(path))

    def test_prompt_without_state_is_silent(self):
        self.assertEqual(self.user_prompt(), (0, "", ""))


class SettingsTests(unittest.TestCase):
    def test_stop_timeout_exceeds_idle_time(self):
        path = os.path.join(REPO, "bin", "ai", "image", "claude-managed-settings.json")
        with open(path) as f:
            hooks = json.load(f)["hooks"]
        stop = hooks["Stop"][0]["hooks"][0]
        self.assertEqual(stop["command"], "idle-handover stop")
        self.assertIs(stop["asyncRewake"], True)
        self.assertGreater(stop["timeout"], ih.IDLE_SECONDS)
        prompt = hooks["UserPromptSubmit"][0]["hooks"][0]
        self.assertEqual(prompt["command"], "idle-handover prompt")
        self.assertLessEqual(prompt["timeout"], 30)


if __name__ == "__main__":
    unittest.main()
