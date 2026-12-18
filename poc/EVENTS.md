# Notable events

Everything ULTRAPROMPT can notice, to pair with effects, banners, sounds,
characters and commentary. Each event comes from data we already receive
(Claude Code hooks, OpenTelemetry, the status line, Neovim itself) or from
our own history on disk.

**Tone:** `+` win · `−` setback · `!` needs you · `~` neutral / funny

**Tier** is the effect budget: how loud the reaction is allowed to be.

| tier | meaning | budget (to be paired) |
|---|---|---|
| 0 | ambient, happens constantly | a blip, a pulse, a card update |
| 1 | small | toast, short sound, small flash |
| 2 | notable | banner, sting, screen flash |
| 3 | big | a character appears (DAEMON, wingman, the psychic, the Elder Spiral…), strobe |
| 4 | legendary | everything at once, rare by design |

**Source:** `hook` Claude Code hook · `otel` OpenTelemetry event/metric ·
`status` status line · `nvim` keys, focus, windows · `derived` computed from
the stream (sequences, windows, thresholds) · `history` from saved stats.
`✓` = detectable today, `◐` = data arrives but needs parsing/rules, `○` = needs new plumbing.

---

## A. You, prompting

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| prompt sent | UserPromptSubmit | ~ | 0 | hook ✓ |
| combo | prompts across sessions within a rolling window (2, 3, 5, 8, 13…) | + | 1→3 escalating | derived ✓ |
| multitasker | prompts into ≥3 different sessions within 60s | + | 2 | derived ✓ |
| essay | prompt > 1,500 chars | ~ | 1 | hook ✓ |
| paste bomb | prompt > 10k chars | ~ | 1 | hook ✓ |
| lazy prompt | ≤ 3 words ("continue", "ok", "yes") | ~ | 1 | hook ✓ |
| polite | "please" / "thank you" | ~ | 1 | hook ◐ |
| rage prompt | mostly caps, "wtf", "no!!", "why" | ~ | 1 | hook ◐ |
| déjà vu | same prompt as last time in that session | ~ | 1 | derived ✓ |
| slash command | prompt starts with `/` | ~ | 0 | hook ✓ |
| queued prompt | prompt sent to a session that is still busy | ~ | 1 | derived ✓ |
| first prompt of the day | first UserPromptSubmit today | + | 2 | history ✓ |
| welcome back | first prompt after ≥ 30 min of no prompts | ~ | 2 | derived ✓ |
| night owl | prompting after midnight / after 3am | ~ | 1 | derived ✓ |

## B. The agent at work (tool calls)

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| tool call | PreToolUse / PostToolUse | ~ | 0 | hook ✓ |
| multi-hit | one batch with ≥3 parallel tool calls | + | 1 | hook ✓ (PostToolBatch) |
| research mode | ≥6 Read/Grep/Glob in a row, no edits | ~ | 1 | derived ✓ |
| edit, by size | lines changed: small < 10, medium 10–50, big 50–200, huge 200–1000, monster 1000+ | + | 0→3 | hook ✓ |
| new file | Write creating a file | + | 1 | hook ✓ |
| full rewrite | Write overwriting an existing file | ~ | 1 | hook ✓ |
| file spree | ≥5 / 10 / 20 files touched in one turn | + | 2 | derived ✓ |
| hammering | same file edited ≥5 times in one turn | ~ | 1 | derived ✓ |
| demolition | one edit removing ≥100 lines more than it adds | ~ | 2 | hook ✓ |
| net negative | turn ends with more lines removed than added | + | 1 | derived ✓ |
| tool failed | PostToolUseFailure | − | 1 | hook ✓ |
| tilt | 3+ tool failures in a row | − | 2 | derived ✓ |
| slow tool | tool > 30s; epic wait > 2 min | ~ | 1 | hook ✓ |
| going online | WebFetch / WebSearch | ~ | 1 | hook ✓ |
| MCP call | tool name `mcp__*` | ~ | 0 | hook ✓ |
| subagent spawned | SubagentStart | + | 1 | hook ✓ |
| swarm | ≥3 subagents live at once | + | 2 | derived ✓ |
| todo checked | TodoWrite marks an item done / TaskCompleted | + | 1 | hook ◐ |
| list cleared | every todo done | + | 2 | hook ◐ |
| plan ready | ExitPlanMode | + | 1 | hook ✓ |
| question for you | AskUserQuestion tool | ! | 1 | hook ✓ |
| interrupted | Esc mid-tool (is_interrupt / Interrupt) | ~ | 1 | hook ✓ |
| first of its kind | first use of a tool type today | ~ | 0 | history ✓ |

## C. Shell commands, by kind

Classified from the Bash command (and exit status), each with pass/fail.

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| tests pass / fail | test runner commands | +/− | 1 | hook ✓ |
| red → green | a failing test run, then passing, same session | + | 2 | derived ✓ |
| first try | tests pass on the first run after edits | + | 2 | derived ✓ |
| flaky | fail → pass with no edits in between | ~ | 1 | derived ✓ |
| green streak | N passing runs in a row | + | 1→2 | derived ✓ |
| build pass / fail | build commands (make, tsc, cargo build, go build…) | +/− | 1 | hook ◐ |
| lint clean / dirty | lint/format commands | +/− | 0–1 | hook ◐ |
| dependency install | npm/pip/cargo/brew install | ~ | 1 | hook ◐ |
| big download | curl/wget, large output | ~ | 0 | hook ◐ |
| danger command | `rm -rf`, `sudo`, `chmod 777`, `dd`, `DROP TABLE` | ! | 2 | hook ◐ |
| deploy | terraform apply, kubectl apply, deploy scripts | ! | 3 | hook ◐ |
| migration | db migrate commands | ! | 2 | hook ◐ |
| containers | docker build/run/compose | ~ | 1 | hook ◐ |

## D. Git and shipping

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| commit | `git commit` succeeds / commit.count | + | 2 | hook + otel ✓ |
| push | `git push` succeeds | + | 2 | hook ◐ |
| force push | `git push --force` | ! | 2 | hook ◐ |
| PR opened | `gh pr create` / pull_request.count | + | 3 | hook + otel ✓ |
| merge conflict | "CONFLICT" in output | − | 1 | hook ◐ |
| new branch | `git checkout -b` / `git switch -c` | ~ | 1 | hook ◐ |

## E. Waiting on you

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| needs you | PermissionRequest / Notification permission_prompt | ! | 2 | hook ✓ |
| scary ask | permission for a danger/deploy/force-push command | ! | 3 | derived ✓ |
| neglect | still waiting after 1 min / 5 min (escalating nag) | ! | 2→3 | derived ✓ |
| reflexes | answered a permission in < 2s | + | 1 | derived ✓ |
| denied | PermissionDenied | ~ | 1 | hook ✓ |
| agent idle | Notification idle_prompt (agent waiting for input) | ~ | 1 | hook ✓ |

## F. Turn outcomes

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| turn done | Stop | + | 1 | hook ✓ |
| done while you were away | finished in a session you weren't looking at | + | 1 | derived ✓ |
| speedrun | turn with edits done in < 15s | + | 1 | derived ✓ |
| marathon | turn > 10 min / > 30 min | ~ | 2 | derived ✓ |
| big turn | ≥ 25 / 50 tool calls in one turn | + | 2 | derived ✓ |
| flawless | ≥ 5 tools, zero failures, tests passed | + | 2 | derived ✓ |
| turn crashed | StopFailure (API error ended the turn) | − | 2 | hook ✓ |
| double / triple kill | 2 / 3+ sessions finish within 5s of each other | + | 3 | derived ✓ |
| all clear | every session idle or done at the same time | + | 3 | derived ✓ |

## G. Sessions

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| session start | SessionStart (startup / resume / clear / compact) | ~ | 1 | hook ✓ |
| full house | 3 / 5 / 8 sessions open | + | 2 | derived ✓ |
| session ended | SessionEnd / process exits cleanly | ~ | 1 | hook ✓ |
| session crashed | process exits non-zero | − | 2 | nvim ✓ |
| switch | Alt-j/k, Alt-1..9 | ~ | 0 | nvim ✓ |
| switch frenzy | ≥5 switches in 10s | ~ | 1 | nvim ✓ |

## H. Context, memory, model

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| context 50 / 75 / 90% | context_window.used_percentage crosses a line | ! | 1 / 2 / 3 | status ✓ |
| memory wipe | PreCompact / PostCompact (auto vs manual) | ~ | 2 | hook ✓ |
| model switch | PostModelSwitch | ~ | 1 | hook ✓ |
| effort change | `effort` field changes between events | ~ | 1 | hook ◐ |
| instructions loaded | InstructionsLoaded (CLAUDE.md etc.) | ~ | 0 | hook ✓ |
| file changed under it | FileChanged (edited outside the agent) | ~ | 0 | hook ✓ |

## I. Money, tokens, speed

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| spend milestones | today crosses $1 / $5 / $10 / $25 / $50 / $100 | ~ | 2→3 | otel ✓ |
| pricey request | one API request > $0.50 | ~ | 1 | otel ✓ |
| token milestones | today crosses 100k / 1M / 10M tokens | + | 2 | otel ✓ |
| cache money | request with ≥ 95% cache hits | + | 0 | otel ✓ |
| lag | time to first token > 10s | − | 1 | otel ✓ |
| instant | time to first token < 500ms | + | 0 | otel ✓ |
| API error | api_error (rate limited, overloaded, 5xx) | − | 2 | otel ✓ |
| rate limit near | rate_limits used ≥ 80% / 95% | ! | 2 / 3 | status ◐ |
| line milestones | today crosses 100 / 1k / 10k lines changed | + | 2→3 | derived ✓ |
| tool milestones | today crosses 100 / 500 / 1,000 tool calls | + | 2→3 | derived ✓ |

## J. Records and streaks (history)

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| new personal best | most prompts in an hour, biggest diff, longest turn, most tools in a turn, most sessions at once, longest green streak, fastest red→green, biggest day | + | 3 | history ◐ |
| day streak | used ULTRAPROMPT 3 / 7 / 30 days in a row (shown at startup) | + | 2→4 | history ◐ |
| first ever | first commit, first PR, first deploy, first 1,000-line day… | + | 3 | history ◐ |

## K. The human

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| typing speed | WPM while writing a prompt (> 80 / > 120) | + | 0–1 | nvim ○ |
| are you still there | no keys or prompts for 5 min while agents work | ~ | 1 | nvim ○ |
| while you were away | terminal regains focus after agents finished | ~ | 2 | nvim ✓ |
| Esc spam | ≥ 4 Esc / Ctrl-C in 2s | ~ | 1 | nvim ○ |
| mind read | back at the desk after 5+ min: the psychic comments on how you have used the app since launch (half the time, ≤ every 2h) | ~ | 3 | nvim ✓ |
| hands off | a watched pot: the psychic moves your sessions if you keep still (half the time, ≤ every 30 min) | ~ | 3 | nvim ✓ |
| blackout | an all-caps prompt: the app "quits" to a fake shell prompt (half the time, ≤ every 4h) | ~ | 3 | derived ✓ |
| prophecy | 1 in 25 prompts after the day's 5th: the psychic names your next prompt's first word | ~ | 3 | derived ✓ |
| prophecy fulfilled / failed | the next prompt starts with that word, or not | + / ~ | 3 / 1 | derived ✓ |
| cosmic wisdom | all-time prompt milestones (100, 250, 500, 1k…), half of marathon turns, 1 in 40 prompts after the day's 10th (≤ every 2h): the Elder Spiral speaks | ~ | 3 | history ✓ |

## L. Ambient

| event | trigger | tone | tier | source |
|---|---|---|---|---|
| app start | ULTRAPROMPT opens (with streak, yesterday's totals) | ~ | 2 | nvim ✓ |
| hour chime | top of the hour while agents are busy | ~ | 0 | nvim ✓ |
| quit report | on exit: the session's totals, records broken | + | 2 | nvim ✓ |

---

## Pairing rules (to decide next)

- **Cooldowns** per event and per tier, so a tier 3 can't fire every few seconds.
- **Escalation**: repeats of the same event climb tiers (combo 2 → 3 → 5…), and calm
  periods reset them.
- **Focus**: background sessions get toasts; the session you're watching gets the
  big stuff.
- **One stage**: characters take turns (the demo's queue), small effects overlap freely.
- **Variety**: each event gets a pool of banners / lines / sounds, picked without
  immediate repeats.
