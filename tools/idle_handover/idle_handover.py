"""Claude Code hooks that make the lead write its handover when the user goes idle.

`stop` (Stop hook, asyncRewake) is itself the timer: after a main-session turn with
context >= PREPARE_TOKENS it records its pid and sleeps IDLE_SECONDS, then exits 2 with
a wake text on stderr, which wakes the idle lead on a warm cache. `prompt`
(UserPromptSubmit hook) kills it when the user writes. Below the threshold nothing is
armed. Phases per session: armed (timer sleeping), checked (woken for running
subagents; the next Stop re-arms, counter + 1), done (handover wake sent, or the
restart limit reached; silent until a user message). Stdlib only; every failure
exits 0 without output, so a broken hook never blocks the lead.

# reads-outside: Claude Code 2.1.352 hook input on stdin: Stop {session_id,
#   transcript_path, agent_id (subagent only; absent in the main session),
#   stop_hook_active}; UserPromptSubmit {session_id, prompt}. The hook option
#   asyncRewake (run in the background, wake the model on exit 2, stderr as the
#   text) and the timeout that caps an async hook (so it must exceed IDLE_SECONDS).
# reads-outside: the `prompt` of a wake or a subagent report starts with
#   "<task-notification>" (observed 2.1.337); the report of a subagent that hands back
#   starts with "<agent-message from=" (observed 2.1.352); prompt() skips both.
# reads-outside: hook environment, Claude Code 2.1.352: CLAUDE_CODE_ENTRYPOINT is "cli"
#   in an interactive and in a `claude --bg` session, "sdk-cli" in print mode (`claude -p`,
#   the Agent SDK), where an armed timer would hold the run for IDLE_SECONDS; and CLAUDE_PID,
#   the pid of the Claude Code process, the same for every session id it hosts (/clear).
# reads-outside: /proc/<pid>/stat field 22 (start time), Linux only.
# reads-outside: subagent files dirname(transcript_path)/<session_id>/subagents/
#   agent-<id>.meta.json {description, finished} and agent-<id>.jsonl
#   (assistant entries: message.content text/tool_use).
"""

import json
import os
import re
import signal
import sys
import tempfile
import time

from tools.context_statusline.statusline import (
    PREPARE_TOKENS,
    last_reply,
    subagents_dir,
)

IDLE_SECONDS = 1800
# Environment variable that shortens IDLE_SECONDS (tests and the live acceptance run).
ENV_IDLE_SECONDS = "IDLE_HANDOVER_TEST_SECONDS"
# Environment variable that replaces PREPARE_TOKENS here (the live acceptance run, which has no
# 250k-token session to hand).
ENV_PREPARE_TOKENS = "IDLE_HANDOVER_TEST_TOKENS"
# About 2.5 h of warm wakes after the last user message (each keeps the 1 h cache
# alive at ~0.1x of the context; one cold reload costs ~2x), then the handover.
MAX_TIMER_RESTARTS = 4

ENV_ENTRYPOINT = "CLAUDE_CODE_ENTRYPOINT"
INTERACTIVE_ENTRYPOINT = "cli"
ENV_OWNER_PID = "CLAUDE_PID"
STATE_DIRNAME = "idle-handover"
PHASE_ARMED = "armed"
PHASE_CHECKED = "checked"
PHASE_DONE = "done"
# Prompts the harness itself sends (not the user): a wake or a background report
# ("<task-notification>", 2.1.337) and a subagent hand-back ("<agent-message from=",
# 2.1.352). A user message starts with neither.
HARNESS_PROMPT_PREFIXES = ("<task-notification>", "<agent-message")
SESSION_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,128}$")
TAIL_BYTES = 64 * 1024

HANDOVER_WAKE = """\
The user has been silent for the idle period and your context is at or above the handover threshold. Your cache is warm now; a cold resume later costs about twice as much. Do this now, before anything else:
1. Assess whether anything in the process could be improved. Write a short process note in its own section at the top of the handover. Each point names a concrete event of this session (what happened, where). If there is no such event, write one sentence saying there are no remarks. Do not run a process report or write proposals; the human decides whether to turn the note into proposals.
2. Then write and check the handover as the skill handover states.
If you already wrote the handover after the user's last message (for example when the last agent reported) and nothing changed since, say so in one line instead of writing it again.
Do not start other work.
"""

CHECK_WAKE = """\
The user has been silent for the idle period and your context is at or above the handover threshold, but subagents are still running (listed below). Do not write the handover yet. Look at each listed agent (is the transcript growing since the previous check, what did it do last, how old is its last write) and decide yourself whether any is stalled, looping or otherwise abnormal and whether to stop it; there is no automatic rule. Name any agent you judged abnormal in the handover later, with what you saw and what you decided. Then end your turn; the timer restarts by itself and the cache stays warm.
If the last running agent reports, write the handover at once (with the process note first), without waiting for the next timer. Likewise, if you judge that none of the listed agents is really running (for example an unfinished entry of an agent that is not among your tasks, stopped or lost), write the handover at once and name that agent in it.
"""

LIMIT_NOTE = """\
The restart limit is reached, so the handover is due although these agents are still unfinished. List them in the handover, and name each one you judge abnormal with what you saw and what you decided.
"""


def idle_seconds():
    try:
        return float(os.environ[ENV_IDLE_SECONDS])
    except (KeyError, ValueError):
        return IDLE_SECONDS


def prepare_tokens():
    try:
        return int(os.environ[ENV_PREPARE_TOKENS])
    except (KeyError, ValueError):
        return PREPARE_TOKENS


def state_dir():
    base = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(
        os.path.expanduser("~"), ".claude"
    )
    return os.path.join(base, STATE_DIRNAME)


def state_path(session):
    return os.path.join(state_dir(), session)


def owner_pid():
    try:
        return int(os.environ[ENV_OWNER_PID])
    except (KeyError, ValueError):
        return None


def kill_timer(state):
    """SIGTERM the timer a state names, only when /proc says it is that process."""
    pid, start = state.get("pid"), state.get("start")
    if (
        isinstance(pid, int)
        and pid > 1
        and start is not None
        and proc_start(pid) == start
    ):
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass


def retire_other_sessions(session):
    """/clear gives the same Claude Code process a new session id, and the old
    session's timer would wake the new one: kill and remove every other state of
    this process (same CLAUDE_PID)."""
    owner = owner_pid()
    if owner is None:
        return
    try:
        names = os.listdir(state_dir())
    except OSError:
        return
    for name in names:
        if name == session or not SESSION_ID_RE.match(name):
            continue
        state = read_state(name)
        if state is not None and state.get("owner") == owner:
            kill_timer(state)
            remove_state(name)


def read_state(session):
    path = state_path(session)
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def write_state(session, state):
    """Atomic write; a link under the name is replaced, never followed."""
    directory = state_dir()
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".tmp-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(state, f)
        os.replace(tmp, state_path(session))
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def remove_state(session):
    try:
        os.unlink(state_path(session))
    except OSError:
        pass


def proc_start(pid):
    """Start time (clock ticks since boot) of a process from /proc, or None."""
    try:
        with open(f"/proc/{int(pid)}/stat", encoding="utf-8") as f:
            text = f.read()
        return text[text.rindex(")") + 2 :].split()[19]
    except (OSError, ValueError, IndexError, TypeError):
        return None


def running_agents(data):
    """[(stem, description, size, mtime)] for every meta without finished: true.

    No staleness cut (unlike the status line's live_agents): a stalled agent is the
    case the check wake exists for.
    """
    directory = subagents_dir(data)
    if not directory:
        return []
    try:
        names = sorted(os.listdir(directory))
    except OSError:
        return []
    agents = []
    for name in names:
        if not name.endswith(".meta.json"):
            continue
        stem = name[: -len(".meta.json")]
        try:
            with open(os.path.join(directory, name), encoding="utf-8") as f:
                meta = json.load(f)
        except (OSError, ValueError):
            continue
        if not isinstance(meta, dict) or meta.get("finished") is True:
            continue
        try:
            st = os.stat(os.path.join(directory, stem + ".jsonl"))
            size, mtime = st.st_size, st.st_mtime
        except OSError:
            size, mtime = 0, 0.0
        agents.append(
            (stem, str(meta.get("description") or ""), size, mtime, directory)
        )
    return agents


def last_action(path):
    """One short line on the last assistant entry of a transcript."""
    try:
        with open(path, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - TAIL_BYTES))
            lines = f.read().splitlines()
    except OSError:
        return "no transcript"
    for raw in reversed(lines):
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(entry, dict) or entry.get("type") != "assistant":
            continue
        content = (entry.get("message") or {}).get("content")
        if not isinstance(content, list):
            continue
        tool = next(
            (
                c.get("name")
                for c in content
                if isinstance(c, dict) and c.get("type") == "tool_use"
            ),
            None,
        )
        text = next(
            (
                c.get("text")
                for c in content
                if isinstance(c, dict) and c.get("type") == "text"
            ),
            "",
        )
        text = " ".join(str(text).split())[:120]
        return f"tool {tool}; text: {text}" if tool else f"text: {text}"
    return "no assistant entry"


def agent_lines(agents, previous, now):
    lines = []
    for stem, desc, size, mtime, directory in agents:
        prev = previous.get(stem)
        growth = (
            "new since the last check"
            if prev is None
            else f"{size - prev:+d} bytes since the last check"
        )
        age = int(now - mtime) if mtime else -1
        action = last_action(os.path.join(directory, stem + ".jsonl"))
        lines.append(
            f"- {stem} ({desc or 'no description'}): transcript {size} bytes, "
            f"{growth}, last write {age if age >= 0 else '?'} s ago; last action: {action}"
        )
    return "\n".join(lines) + "\n"


def _session(data):
    session = data.get("session_id")
    return (
        session if isinstance(session, str) and SESSION_ID_RE.match(session) else None
    )


def _read_input(stdin):
    try:
        data = json.loads(stdin.read())
    except (ValueError, OSError):
        return None
    return data if isinstance(data, dict) else None


def stop(data, stderr):
    if "agent_id" in data or os.environ.get(ENV_ENTRYPOINT) != INTERACTIVE_ENTRYPOINT:
        return 0
    session = _session(data)
    transcript = data.get("transcript_path")
    if session is None or not isinstance(transcript, str):
        return 0
    retire_other_sessions(session)
    reply = last_reply(transcript)
    if reply is None or reply[0] < prepare_tokens():
        return 0
    state = read_state(session)
    restarts = 0
    previous = {}
    if state is not None:
        if state.get("phase") != PHASE_CHECKED:
            return 0
        restarts = int(state.get("restarts", 0)) + 1
        previous = state.get("sizes") or {}
    me = os.getpid()
    write_state(
        session,
        {
            "phase": PHASE_ARMED,
            "pid": me,
            "start": proc_start(me),
            "restarts": restarts,
            "sizes": previous,
            "owner": owner_pid(),
        },
    )
    time.sleep(idle_seconds())
    # A killed timer never gets here; a replaced or removed state means another owner.
    state = read_state(session)
    if state is None or state.get("pid") != me:
        return 0
    reply = last_reply(transcript)
    if reply is None or reply[0] < prepare_tokens():
        remove_state(session)
        return 0
    now = time.time()
    agents = running_agents(data)
    sizes = {a[0]: a[2] for a in agents}
    if agents and restarts < MAX_TIMER_RESTARTS:
        write_state(
            session,
            {
                "phase": PHASE_CHECKED,
                "pid": None,
                "restarts": restarts,
                "sizes": sizes,
                "owner": owner_pid(),
            },
        )
        stderr.write(CHECK_WAKE + agent_lines(agents, previous, now))
    else:
        write_state(
            session,
            {
                "phase": PHASE_DONE,
                "pid": None,
                "restarts": restarts,
                "sizes": sizes,
                "owner": owner_pid(),
            },
        )
        stderr.write(HANDOVER_WAKE)
        if agents:
            stderr.write(LIMIT_NOTE + agent_lines(agents, previous, now))
    stderr.flush()
    return 2


def prompt(data):
    text = data.get("prompt")
    if isinstance(text, str) and text.lstrip().startswith(HARNESS_PROMPT_PREFIXES):
        return 0
    session = _session(data)
    if session is None:
        return 0
    retire_other_sessions(session)
    state = read_state(session)
    if state is None:
        return 0
    kill_timer(state)
    remove_state(session)
    return 0


def main(argv=None, stdin=None, stdout=None, stderr=None):
    argv = sys.argv[1:] if argv is None else argv
    stdin = stdin or sys.stdin
    stderr = stderr or sys.stderr
    try:
        data = _read_input(stdin)
        if data is None or len(argv) != 1:
            return 0
        if argv[0] == "stop":
            return stop(data, stderr)
        if argv[0] == "prompt":
            return prompt(data)
    except Exception:  # noqa: BLE001  a hook must never block the lead
        return 0
    return 0
