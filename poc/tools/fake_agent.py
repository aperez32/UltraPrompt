#!/usr/bin/env python3
"""A fake coding agent, for demos and tests. No model, no tokens, no network
beyond 127.0.0.1.

It runs in a session terminal like the real agent, prints a transcript in the
same spirit, and reports the same telemetry a real Claude Code session does to
ULTRAPROMPT's local server: HTTP hooks (/hook), OpenTelemetry logs and metrics
(/v1/logs, /v1/metrics) and the status line (/status). So everything behind
it (event bus, stats, sidebar cards, alerts, dashboard) runs for real.

Environment (set by ULTRAPROMPT for every session it starts):
  UP_TOKEN, UP_SESSION, OTEL_EXPORTER_OTLP_ENDPOINT
  UP_FAKE_NAME      label shown in the header
  UP_FAKE_SCRIPT    scenarios for the first prompts, in order, comma
                    separated (api, frontend, infra, ship, chaos, brain,
                    quick, finale); after that UP_FAKE_DEFAULT, or random
  UP_FAKE_SPEND     dollars the "brain" scenario reports in one request
  UP_FAKE_TOKENS    tokens the "brain" scenario reports
  UP_FAKE_SPEED     time multiplier (0.1 = ten times faster)
"""
import json
import os
import random
import shutil
import sys
import time
import urllib.request

try:
    import readline  # noqa: F401  (line editing, and no ~1KB cap on pasted prompts)
except ImportError:
    pass

BASE = os.environ.get("OTEL_EXPORTER_OTLP_ENDPOINT", "").rstrip("/")
TOKEN = os.environ.get("UP_TOKEN", "")
SID = os.environ.get("UP_SESSION", "fake")
NAME = os.environ.get("UP_FAKE_NAME", "fake agent")
SCRIPT = [x for x in os.environ.get("UP_FAKE_SCRIPT", "").split(",") if x]
DEFAULT = os.environ.get("UP_FAKE_DEFAULT", "")
SPEED = float(os.environ.get("UP_FAKE_SPEED", "1") or 1)
CWD = os.getcwd()
MODEL = "fake-1"

# ---- terminal ---------------------------------------------------------------

def c(code, s):
    return f"\x1b[{code}m{s}\x1b[0m"

DIM, BOLD, RED, GREEN, YELLOW, CYAN, MAG = "2", "1", "31", "32", "33", "36", "35"

def out(s=""):
    sys.stdout.write(s + "\n")
    sys.stdout.flush()

def width():
    return max(40, min(100, shutil.get_terminal_size((80, 24)).columns - 2))

SPIN = "·✢✳✶✻✽✻✶✳✢"
VERBS = ["Thinking", "Pondering", "Scheming", "Computing", "Noodling", "Percolating", "Reticulating"]

def work(secs, verb=None):
    """Wait with a spinner line, like an agent thinking."""
    verb = verb or random.choice(VERBS)
    end = time.time() + secs * SPEED
    t0 = time.time()
    i = 0
    while time.time() < end:
        el = int(time.time() - t0)
        sys.stdout.write(f"\r\x1b[2K{c(MAG, SPIN[i % len(SPIN)])} {c(MAG, verb + '…')} {c(DIM, f'({el}s · ctrl-c to interrupt)')}")
        sys.stdout.flush()
        i += 1
        time.sleep(min(0.1, max(0.0, end - time.time())))
    sys.stdout.write("\r\x1b[2K")
    sys.stdout.flush()

# ---- telemetry --------------------------------------------------------------

def post(path, doc):
    if not BASE:
        return ""
    req = urllib.request.Request(BASE + path, data=json.dumps(doc).encode(),
                                 headers={"x-up-token": TOKEN, "content-type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=3) as r:
            return r.read().decode("utf-8", "replace")
    except Exception:
        return ""

def hook(kind, **p):
    p.update(hook_event_name=kind, session_id=SID, cwd=CWD)
    post("/hook", p)

def otel_attr(k, v):
    if isinstance(v, bool):
        return {"key": k, "value": {"boolValue": v}}
    if isinstance(v, int):
        return {"key": k, "value": {"intValue": str(v)}}
    if isinstance(v, float):
        return {"key": k, "value": {"doubleValue": v}}
    return {"key": k, "value": {"stringValue": str(v)}}

def resource():
    return {"attributes": [otel_attr("service.name", "fake-agent"), otel_attr("session.id", SID)]}

def api_request(cost, tin, tout, cache):
    attrs = {"event.name": "api_request", "session.id": SID, "model": MODEL, "cost_usd": cost,
             "input_tokens": tin, "output_tokens": tout, "cache_read_tokens": cache,
             "cache_creation_tokens": random.randint(0, 2000),
             "ttft_ms": random.randint(400, 1400), "duration_ms": random.randint(1500, 6000)}
    now = str(time.time_ns())
    post("/v1/logs", {"resourceLogs": [{"resource": resource(), "scopeLogs": [{"logRecords": [{
        "timeUnixNano": now, "body": {"stringValue": "claude_code.api_request"},
        "attributes": [otel_attr(k, v) for k, v in attrs.items()]}]}]}]})

LOC = {"added": 0, "removed": 0}

def lines_metric(added, removed):
    LOC["added"] += added
    LOC["removed"] += removed
    points = [{"asInt": str(LOC[t]), "attributes": [otel_attr("type", t), otel_attr("session.id", SID)]} for t in LOC]
    post("/v1/metrics", {"resourceMetrics": [{"resource": resource(), "scopeMetrics": [{"metrics": [{
        "name": "claude_code.lines_of_code.count",
        "sum": {"aggregationTemporality": 2, "isMonotonic": True, "dataPoints": points}}]}]}]})

STATE = {"ctx": random.randint(8, 20), "cost": 0.0, "n": 0}

def status():
    text = post("/status", {"session_id": SID, "model": {"id": MODEL, "display_name": "Fake 1"},
                            "context_window": {"used_percentage": STATE["ctx"]},
                            "cost": {"total_cost_usd": STATE["cost"]}})
    if text:
        out(c(DIM, text.strip()[: width()]))

# ---- transcript -------------------------------------------------------------

def tool_line(name, arg):
    out(f"{c(GREEN, '⏺')} {c(BOLD, name)}({arg})")

def result(s, code=DIM):
    out(f"  {c(DIM, '⎿')}  {c(code, s)}")

def say(text):
    out(f"{c(BOLD, '⏺')} {text}")
    out()

def next_id():
    STATE["n"] += 1
    return f"toolu_fake_{SID[:8]}_{STATE['n']}"

def patch(added, removed, sample):
    lines = [" " + s for s in sample[:1]]
    lines += ["-" + f"old line {i}" for i in range(removed)]
    lines += ["+" + (sample[i % len(sample)] if sample else f"new line {i}") for i in range(added)]
    return [{"oldStart": 1, "oldLines": removed + 1, "newStart": 1, "newLines": added + 1, "lines": lines}]

def run_tool(name, inp, arg, secs, ok=True, response=None, error=None, show=None):
    """PreToolUse -> (work) -> PostToolUse / PostToolUseFailure."""
    tid = next_id()
    hook("PreToolUse", tool_name=name, tool_input=inp, tool_use_id=tid)
    tool_line(name, arg)
    t0 = time.time()
    try:
        work(secs, "Running")
    except KeyboardInterrupt:
        hook("PostToolUseFailure", tool_name=name, tool_input=inp, tool_use_id=tid,
             error="Interrupted by user", is_interrupt=True, duration_ms=int((time.time() - t0) * 1000))
        raise
    ms = int((time.time() - t0) * 1000)
    if ok:
        hook("PostToolUse", tool_name=name, tool_input=inp, tool_use_id=tid, tool_response=response or {}, duration_ms=ms)
    else:
        hook("PostToolUseFailure", tool_name=name, tool_input=inp, tool_use_id=tid, error=error or "Exit code 1", duration_ms=ms)
    for line, code in (show or []):
        result(line, code)
    STATE["ctx"] = min(97, STATE["ctx"] + random.randint(1, 4))

def api(cost=None):
    cost = cost if cost is not None else round(random.uniform(0.002, 0.012), 4)
    STATE["cost"] += cost
    api_request(cost, random.randint(400, 3000), random.randint(100, 900), random.randint(20000, 70000))

# steps -----------------------------------------------------------------------

def s_read(path, n, secs=0.6):
    run_tool("Read", {"file_path": f"{CWD}/{path}"}, path, secs,
             response={"type": "text", "file": {"filePath": path, "numLines": n}}, show=[(f"Read {n} lines", DIM)])

def s_grep(pattern, files, secs=0.5):
    run_tool("Grep", {"pattern": pattern, "path": CWD}, f'pattern: "{pattern}"', secs,
             response={"numFiles": files}, show=[(f"Found {files} files", DIM)])

def s_glob(pattern, n, secs=0.4):
    run_tool("Glob", {"pattern": pattern}, f'pattern: "{pattern}"', secs,
             response={"numFiles": n}, show=[(f"Found {n} files", DIM)])

def s_edit(path, added, removed, sample, secs=0.9):
    resp = {"filePath": path, "structuredPatch": patch(added, removed, sample)}
    show = [(f"Updated {path} with {added} addition{'s' * (added != 1)} and {removed} removal{'s' * (removed != 1)}", DIM)]
    for s in sample[:3]:
        show.append(("+ " + s, GREEN))
    if removed:
        show.append(("- old line 1", RED))
    run_tool("Edit", {"file_path": f"{CWD}/{path}", "old_string": "…", "new_string": "…"}, path, secs, response=resp, show=show)
    lines_metric(added, removed)

def s_write(path, n, secs=0.8):
    content = "".join(f"line {i}\n" for i in range(n))
    run_tool("Write", {"file_path": f"{CWD}/{path}", "content": content}, path, secs,
             response={"type": "create", "filePath": path, "content": content}, show=[(f"Wrote {n} lines to {path}", DIM)])
    lines_metric(n, 0)

def s_bash(cmd, ok, lines, secs=1.2):
    code = GREEN if ok else RED
    resp = {"stdout": "\n".join(lines), "stderr": "", "interrupted": False}
    run_tool("Bash", {"command": cmd, "description": cmd}, cmd, secs, ok=ok, response=resp,
             error="Exit code 1\n" + "\n".join(lines), show=[(l, code) for l in lines])

def s_task(desc, secs=2.0):
    hook("SubagentStart", agent_id=next_id(), agent_type="general-purpose")
    tool_line("Task", desc)
    work(secs, "Delegating")
    hook("SubagentStop", agent_id=f"toolu_fake_{SID[:8]}_{STATE['n']}", agent_type="general-purpose")
    result("Done (3 tool uses · 4.1k tokens)")

def s_ask(cmd, then_lines, secs=1.5):
    """A tool that needs permission: waits for the user (or the demo) to answer."""
    tid = next_id()
    inp = {"command": cmd, "description": cmd}
    hook("PreToolUse", tool_name="Bash", tool_input=inp, tool_use_id=tid)
    tool_line("Bash", cmd)
    hook("PermissionRequest", tool_name="Bash", tool_input=inp)
    hook("Notification", notification_type="permission_prompt", message=f"Claude needs your permission to use Bash")
    w = min(60, width())
    out(c(YELLOW, "╭" + "─" * (w - 2) + "╮"))
    out(c(YELLOW, "│") + c(BOLD, " Bash command".ljust(w - 2)) + c(YELLOW, "│"))
    out(c(YELLOW, "│") + f"   {cmd}".ljust(w - 2) + c(YELLOW, "│"))
    out(c(YELLOW, "│") + " Do you want to proceed?".ljust(w - 2) + c(YELLOW, "│"))
    out(c(YELLOW, "│") + "   1. Yes      2. No".ljust(w - 2) + c(YELLOW, "│"))
    out(c(YELLOW, "╰" + "─" * (w - 2) + "╯"))
    t0 = time.time()
    try:
        ans = input(c(YELLOW, "❯ ")).strip().lower()
    except EOFError:
        ans = "n"
    if ans not in ("1", "y", "yes", ""):
        hook("PermissionDenied", tool_name="Bash", tool_input=inp, tool_use_id=tid)
        hook("PostToolUseFailure", tool_name="Bash", tool_input=inp, tool_use_id=tid, error="Permission denied", duration_ms=0)
        result("Denied. Skipping that.", YELLOW)
        return False
    work(secs, "Running")
    resp = {"stdout": "\n".join(then_lines), "stderr": "", "interrupted": False}
    hook("PostToolUse", tool_name="Bash", tool_input=inp, tool_use_id=tid, tool_response=resp,
         duration_ms=int((time.time() - t0) * 1000))
    for l in then_lines:
        result(l, GREEN)
    return True


def s_ctx(pct):
    """Context window fills up (reported through the status line)."""
    STATE["ctx"] = pct
    status()

def s_compact():
    hook("PreCompact", trigger="auto", custom_instructions="")
    out(c(DIM, "✻ Compacting conversation…"))
    work(1.5, "Compacting")
    hook("PostCompact", trigger="auto")
    STATE["ctx"] = 18
    result("Compacted. Context back to 18%", CYAN)
    status()

def s_swarm(n, secs=2.5):
    ids = []
    for i in range(n):
        ids.append(next_id())
        hook("SubagentStart", agent_id=ids[-1], agent_type="general-purpose")
        tool_line("Task", f"subagent {i + 1}: explore part {i + 1}")
    work(secs, "Delegating")
    for a in ids:
        hook("SubagentStop", agent_id=a, agent_type="general-purpose")
    result(f"{n} subagents done (11 tool uses · 38k tokens)")

def s_web(url, secs=0.8):
    run_tool("WebFetch", {"url": url, "prompt": "summarize"}, url, secs,
             response={"bytes": 48213, "code": 200}, show=[("Received 47KB (200 OK)", DIM)])

def s_plan(secs=0.5):
    run_tool("ExitPlanMode", {"plan": "1. migrate 2. test 3. ship"}, "plan ready", secs, response={"approved": True},
             show=[("User approved the plan", GREEN)])

def s_spend():
    cost = float(os.environ.get("UP_FAKE_SPEND", "0") or 0)
    tokens = int(float(os.environ.get("UP_FAKE_TOKENS", "0") or 0))
    if cost <= 0 and tokens <= 0:
        return api()
    STATE["cost"] += cost
    api_request(round(cost, 4), max(1000, tokens // 10), max(500, tokens // 20), max(0, tokens - tokens // 10 - tokens // 20))

# ---- scenarios ----------------------------------------------------------------

def sc_api():
    work(1.0); api(0.004)
    s_read("src/server.ts", 182)
    s_grep("app.use\\(", 4)
    work(0.8); api()
    s_edit("src/middleware/rate.ts", 42, 7, ["export function rateLimit(opts) {", "  const bucket = new TokenBucket(opts)", "  return (req, res, next) => {"])
    s_write("test/rate.test.ts", 31)
    api()
    s_bash("npm test -- rate", False, ["FAIL  test/rate.test.ts", "  ✕ refills tokens after the window (12 ms)", "Tests: 1 failed, 6 passed"], 2.0)
    work(1.2, "Debugging"); api(0.009)
    s_edit("src/middleware/rate.ts", 5, 2, ["  const refill = Math.floor(elapsed / opts.window)", "  bucket.add(refill * opts.rate)"], 0.7)
    s_bash("npm test -- rate", True, ["PASS  test/rate.test.ts", "Tests: 7 passed, 7 total"], 1.8)
    api(0.008)
    say("Added a token-bucket rate limiter (`src/middleware/rate.ts`), wired it into the server, and covered it with 7 tests. All green.")

def sc_frontend():
    work(0.8); api(0.003)
    s_glob("src/components/**/*.tsx", 23)
    s_read("src/components/Navbar.tsx", 140)
    work(0.6); api()
    s_edit("src/components/Navbar.tsx", 64, 12, ["const [open, setOpen] = useState(false)", "<nav className={styles.nav} aria-label=\"main\">", "<MenuButton onClick={() => setOpen(!open)} />"], 1.1)
    s_edit("src/components/Navbar.module.css", 8, 3, [".nav { position: sticky; top: 0 }", "@media (max-width: 640px) {"], 0.6)
    s_bash("npm run lint", True, ["✔ No problems"], 0.9)
    api(0.006)
    say("The navbar is now sticky and collapses into a menu button under 640px. Lint is clean.")

def sc_infra():
    work(0.8); api(0.004)
    s_read("infra/main.tf", 96)
    s_edit("infra/main.tf", 6, 2, ['version = "~> 5.40"', 'instance_type = "t4g.small"'], 0.7)
    s_bash("terraform plan", True, ["Plan: 0 to add, 2 to change, 0 to destroy."], 1.4)
    api()
    s_ask("terraform apply -auto-approve", ["Apply complete! Resources: 0 added, 2 changed, 0 destroyed."], 2.0)
    api(0.005)
    say("Bumped the AWS provider to 5.40 and moved the instance to t4g.small. Applied: 2 resources changed.")

FILES = ["src/app.ts", "src/db.ts", "src/routes/users.ts", "lib/cache.py", "cmd/main.go", "README.md", "src/utils/date.ts", "web/index.html"]

def sc_random():
    work(random.uniform(0.6, 1.4)); api()
    for _ in range(random.randint(2, 5)):
        f = random.choice(FILES)
        r = random.random()
        if r < 0.3:
            s_read(f, random.randint(20, 400))
        elif r < 0.45:
            s_grep(random.choice(["TODO", "export", "def ", "func "]), random.randint(1, 12))
        elif r < 0.75:
            s_edit(f, random.randint(1, 40), random.randint(0, 12), ["// changed by a fake agent", "return result"])
        elif r < 0.9:
            ok = random.random() < 0.7
            s_bash("npm test", ok, ["Tests: 12 passed" if ok else "Tests: 1 failed, 11 passed"], random.uniform(0.8, 2.0))
        else:
            s_task("Explore the codebase", random.uniform(1.0, 2.5))
        if random.random() < 0.5:
            work(random.uniform(0.3, 1.0)); api()
    say(random.choice(["Done.", "All set. Nothing exploded.", "Finished. That was easy.", "Done, and the tests agree."]))


def sc_ship():
    """Clean release: first-try tests, commit, push, PR (FIRST TRY, FLAWLESS, COMMITTED, SHIPPED, PR OPENED)."""
    work(0.8); api()
    s_read("CHANGELOG.md", 80)
    s_edit("src/version.ts", 2, 1, ['export const VERSION = "1.0.0"'], 0.5)
    s_write("docs/release-notes.md", 40)
    s_edit("CHANGELOG.md", 14, 0, ["## 1.0.0", "- rate limiting", "- sticky navbar"], 0.6)
    s_bash("npm test", True, ["Tests: 48 passed, 48 total"], 1.2)
    api()
    s_bash('git add -A && git commit -m "release 1.0.0"', True, ["[main 4f2c1aa] release 1.0.0", " 4 files changed, 57 insertions(+), 1 deletion(-)"], 0.6)
    s_bash("git push origin main", True, ["To github.com:you/weekend-project.git", "   9b1e0c2..4f2c1aa  main -> main"], 0.9)
    s_bash("gh pr create --fill", True, ["https://github.com/you/weekend-project/pull/1"], 0.8)
    api()
    say("Released 1.0.0: tests green, committed, pushed, and the PR is open.")

def sc_chaos():
    """Everything goes wrong, loudly (TILT, danger, HUGE EDIT, MONSTER DIFF, DEMOLITION, BIG TURN)."""
    work(0.6); api()
    for _ in range(3):
        s_bash("npm run build", False, ["error TS2345: Argument of type 'string' is not assignable", "Found 1 error."], 0.6)
    work(0.5, "Panicking")
    s_bash("rm -rf build dist node_modules/.cache", True, [], 0.4)
    s_edit("src/legacy/everything.ts", 230, 40, ["// rewritten from scratch", "export * from './new'"], 0.9)
    s_edit("src/generated/schema.ts", 1100, 180, ["export const schema = {", "  // 1,100 lines of generated types"], 1.2)
    s_edit("src/old/kitchen-sink.ts", 20, 340, ["// what remains"], 0.7)
    for i in range(9):
        s_grep(f"import .* from './old/{i}'", random.randint(1, 4), 0.12)
        s_read(f"src/old/part{i}.ts", random.randint(20, 90), 0.12)
    api()
    say("The build passes now. I deleted some things. You probably did not need them.")

def sc_brain():
    """Deep thinking: research, the web, a plan, a swarm, context filling up and a compaction, big spend."""
    work(0.6); api()
    for f in ["src/app.ts", "src/db.ts", "src/routes/users.ts", "lib/cache.py", "cmd/main.go", "README.md"]:
        s_read(f, random.randint(40, 300), 0.25)
    s_web("https://docs.example.com/migrations")
    s_ctx(55)
    s_plan()
    s_swarm(3)
    s_ctx(78)
    work(0.6, "Synthesizing")
    s_spend()
    s_ctx(93)
    s_compact()
    s_edit("src/db/migrate.ts", 36, 4, ["export async function migrate(db) {", "  await db.schema.alter(…)"], 0.6)
    say("Researched the migration, planned it, had three subagents map the codebase, and wrote it. Context got tight, so I compacted.")

def sc_quick():
    work(0.4); api(0.002)
    s_edit(random.choice(FILES), random.randint(3, 12), random.randint(0, 3), ["// tweak"], 0.3)
    say(random.choice(["Done.", "Fixed.", "Tweaked.", "There you go."]))

def sc_slow():
    """A longer turn (the demo interrupts this one)."""
    work(2.0); api(0.003)
    s_read("src/app.ts", 120, 1.5)
    work(3.0, "Overthinking")
    say("Done, eventually.")

def sc_finale():
    """Same fixed timing in every agent, so they finish together (TRIPLE KILL)."""
    work(0.5, "Shipping")
    s_edit("src/final.ts", 5, 1, ["// the last line of the weekend"], 0.4)
    s_bash("npm test", True, ["Tests: 52 passed, 52 total"], 0.6)
    say("Shipped.")

SCENARIOS = {"api": sc_api, "frontend": sc_frontend, "infra": sc_infra, "ship": sc_ship, "chaos": sc_chaos,
             "brain": sc_brain, "quick": sc_quick, "slow": sc_slow, "finale": sc_finale, "random": sc_random}

# ---- main loop ------------------------------------------------------------------

def header():
    w = min(60, width())
    out(c(MAG, "╭" + "─" * (w - 2) + "╮"))
    out(c(MAG, "│") + c(BOLD, f" ✻ fake agent · {NAME}".ljust(w - 2)) + c(MAG, "│"))
    out(c(MAG, "│") + c(DIM, " scripted for demos: no model, no tokens, $0.00".ljust(w - 2)) + c(MAG, "│"))
    out(c(MAG, "│") + c(DIM, f" cwd: {CWD}"[: w - 2].ljust(w - 2)) + c(MAG, "│"))
    out(c(MAG, "╰" + "─" * (w - 2) + "╯"))
    out()

def main():
    header()
    hook("SessionStart", source="startup", model=MODEL)
    status()
    while True:
        try:
            prompt = input(c(BOLD, "❯ "))
        except EOFError:
            hook("SessionEnd", reason="exit")
            return
        except KeyboardInterrupt:
            out()
            continue
        if not prompt.strip():
            continue
        out()
        hook("UserPromptSubmit", prompt=prompt)
        name = SCRIPT.pop(0) if SCRIPT else DEFAULT
        scenario = SCENARIOS.get(name)
        try:
            (scenario or sc_random)()
            hook("Stop", stop_hook_active=False)
        except KeyboardInterrupt:
            sys.stdout.write("\r\x1b[2K")
            result("Interrupted by user", RED)
            hook("Interrupt")
        status()
        out()

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
