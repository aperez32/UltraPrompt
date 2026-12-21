# Features

Everything ULTRAPROMPT layers on top of your agents. The design notes behind it are in
[EVENTS.md](EVENTS.md) (what counts as a notable event) and [TACTICS.md](TACTICS.md)
(the slot-machine and mobile-game tactics it borrows).

## The game layer

`lua/up/game.lua` pairs the notable events in [EVENTS.md](EVENTS.md) with
effects by tier, each rule with a cooldown, using the tactics in
[TACTICS.md](TACTICS.md):

- **combo meter** (`combo.lua`): prompts within 90s of each other chain a
  combo (rising notes, COMBO ×3/5/8/13/21 banners, coins, the wingman at ×8);
  every tool call scores points × combo, failures still get "+5 for trying";
  the meter drains in the sidebar, and a high score gets its own banner
- **XP and levels** (`xp.lua`): prompts, tool calls (failures earn a little),
  turns, lines and every notable event pay XP, multiplied by the live combo.
  Levels come fast, then slow hard (120 XP for LV 2, about 7,500 from LV 10
  to 11), and a rule's bonus shrinks each time it fires in a day (full, 1/2,
  1/3...), so steady work levels you, not farming one trick; the bar starts
  20% full; titles climb from Prompt Intern through 10x Vibe Lord to
  Touched Grass Once. Level and bar sit at the top of the sidebar with "+N XP"
  rising off it; LEVEL UP banners, PROMOTED stamps with a wingman radio call,
  and DAEMON at levels 5, 10 and 20. Demos level up on a throwaway progression
- **achievements** (`achievements.lua`): 66, unlocked once and kept, in four
  rarities (common 25 XP, rare 75, epic 200, legendary 500), from game rules
  (some after N times), all-time counters, levels and slot outcomes. A
  console-style box slides up from the bottom with a chime; legendary ones
  also get a LEGENDARY banner and coins; secret ones show as ??? until earned.
  Alt-a / `:UpAchievements` lists them
- **juice** (`juice.lua`): numbers rising off session cards, coin showers and
  confetti on a see-through layer, float shake, impact flashes, a rising tick
  per tool call
- **rules**: big / huge / monster edits, demolition, tilt, red → green, first
  try, flawless, commits, pushes, PRs, danger commands, scary permission asks,
  double / triple kill, all clear, speedrun, marathon, swarm, context 50/75/90%,
  memory wipe, spend and token milestones, full house, lazy / rage / polite
  prompts, night owl, good morning, welcome back
- **you, in the app** (`human.lua`): what you do in ULTRAPROMPT itself. Keys
  are counted, never kept. A burst of session switches (each at most 3s after
  the last) climbs a ladder: CHANNEL SURFING at 5, SWITCH FRENZY 10, CAN'T
  DECIDE 20 (the wingman), DAEMON at 35 ("you are pacing the hallway"), ZAPPING
  50, SPIN CYCLE 70, CENTRIFUGE 95 and VERTIGO at 120. Also PING PONG between
  two sessions, a GRAND TOUR of all of them, checking on a working agent
  (watched pot), typing speed and KEYBOARD WARRIOR, Esc and Backspace mashing,
  walking away and coming back, "are you still there?", and closing a session
  right after opening it. A prompt sent while the agent works is QUEUED;
  Ctrl-Enter forces it in: a SEND NOW slam (shake, white flash, boom), counting
  up if you keep doing it. And slacking: with nothing running and nothing
  sent (terminal focused, nothing waiting on you), a toast at 3 minutes, DAEMON
  wanting more agents at 6 ("Only 1 agent? I expected an army, insect."), the
  Elder Spiral at 12, once per idle stretch
- **voices**: DAEMON outranks the wingman. A radio call that lands while DAEMON
  talks waits for him to finish (and is dropped if it would be more than 5s
  late), so his lines are never cut off
- **banners** (`banner.lua`): ten styles placed around the stage (never over
  the sidebar): slam, stamp, slide, ticker, neon, glitch, fire, drop, zoom,
  assemble; up to two at once without overlapping, the rest queued by
  importance. Lettering comes from 24 FIGlet/TOIlet fonts (ANSI Shadow, DOS
  Rebel, Bloody, Future, Pagga…, from pyfiglet's collection; see THIRD_PARTY.md) read by
  `figlet.lua`, honoring each font's layout and skipping fonts that lack a
  character. Events pick a fitting style (stamps for shipping, glitch for bad
  news, fire for streaks); the rest are random, never the same twice in a row
- **THE GREAT GREPPO** (`psychic.lua`): an original fourth-wall psychic, a
  levitating 3D ASCII brain with psychic ripples. When you come back to your
  desk it "reads your mind": meta commentary on how you have been using the
  app since it started (switching sessions, mashing Esc, holding backspace,
  walking away, approving permissions without reading them, your shortest
  prompts quoted back at you, shouting, saying please, typing speed), filled in
  with the app's own numbers when it hasn't watched you long. Once in a while
  it names the first word of your next prompt (PROPHECY FULFILLED, or the
  spirits misheard you). In the demos it also tells you to take your hands off
  the keyboard and switches your sessions "with its mind", and "quits" the app
  to a fake shell prompt (`:UpPsychic hands|blackout` anywhere). It only knows what
  ULTRAPROMPT saw: it never reads other projects, Claude transcripts or shell
  history, and what it watches stays in memory until you quit
- **THE ELDER SPIRAL** (`galaxy.lua`): an original sage who is a spiral
  galaxy, with lines like "He who controls the prompts controls the
  universe." It speaks at all-time prompt milestones (100, 250, 500,
  1,000…), now and then after a 10-minute marathon turn, rarely at random
  once you have sent a few prompts, when you keep checking on a working agent
  ("A watched agent never finishes. Look at the stars instead.") and, now and
  then, after a prompt in capital letters ("Shout into the void if you must.
  The void has heard worse."). A few thousand stars on two logarithmic
  arms around a golden core, with pink nebulae, tilted and turning; every
  cell is shaded by the starlight landing in it, donut-style. It spins in out
  of a point of light, its core pulses as it speaks (a voice from across the
  void: macOS's Grandpa slowed, doubled and drowned in reverb by
  `tools/voice_fx.py`, rendered while it spins in and cached),
  and it collapses back to a point when it is done. No model file: drawn in
  Lua each frame
- **PROMPT SLOTS** (`slots.lua`): some prompts pull a slot machine (near
  misses, losses disguised as wins, anticipation) somewhere new each time;
  `:UpSlots [outcome]`

## Windows

One ULTRAPROMPT holds several windows, one project each (`windows.lua`: a Neovim
tab page with its own folder, agents, sidebar and cards). Alt-h / Alt-l flip,
Alt-w picks one or opens one for a project folder, Alt-Shift-x closes the
current one (its agents end and can be resumed; it asks again while they work,
and the last window stays). `:UpWindow [dir]` and `:UpWindowClose` do the same
by command. The bottom left shows the others:
`1 ultraprompt · 2 blog ✓ · 3 weekend ‼1 ⠹2` (done, needs you, working).
XP, achievements and the characters are shared. Alt-q counts busy agents in
every window; Alt-c and a restart bring every window back.

- **BREAKING NEWS** (`news.lua`): a red crawl along the bottom when an agent in
  another window finishes, fails or needs you
- **CROSSOVER EPISODE**: agents in two windows finish within 20 seconds
- **EMPIRE**: every window has an agent working
- **GHOST TOWN**: nothing running in any window for 3 minutes (instead of the
  slacking toast)

## Demos

Two demos and a tour, free (fake agents from `tools/fake_agent.lua`: scripted
transcripts, no model): the demos take about a minute each. The fake agents report the same
hooks, OpenTelemetry and status line a real Claude Code session does, through
the real pipeline, so everything on screen is the real thing reacting.

- **Demo 1, the workday** (`bin/ultraprompt --demo`, `:UpDemo`): three agents
  get prompts; sidebar cards, done / needs-you / failed alerts, a BIG EDIT,
  the donut while they all work, the psychic switching your sessions with
  its mind, DAEMON demanding you approve `terraform apply`, TESTS RED then
  GREEN, a slot near miss, DOUBLE KILL, then the wingman, KILL STREAK,
  DAEMON's verdict, the psychic foretelling "ship it" (PROPHECY FULFILLED), a
  jackpot and the dashboard.
- **Demo 2, chaos mode** (`bin/ultraprompt --demo2`, `:UpDemo 2`): prompts
  chained to COMBO ×13 (HEATING UP, ON FIRE, RAMPAGE with the wingman,
  GODLIKE), lazy / all-caps / polite / essay prompts (the all-caps one makes
  the psychic fake a quit to your shell), an interrupt. A shipper
  (FIRST TRY, COMMITTED, SHIPPED, PR OPENED, FLAWLESS), a wrecker (TILT,
  `rm -rf` with DAEMON's blessing, HUGE EDIT, MONSTER DIFF, DEMOLITION, BIG
  TURN) and a thinker (research mode, the web, a plan, SWARM, context
  50/75/90%, MEMORY WIPE, spend and token milestones). A slot triple and a
  fake "WIN!", TRIPLE KILL, DAEMON's verdict, the psychic reading how you
  prompted (it quotes your laziest prompts back) and a NEW HIGH SCORE.
  `:UpPsychic` during a demo waits its turn on the demo's stage.

- **The feature tour** (`bin/ultraprompt --tour`, `:UpTour`, about three
  minutes): every feature once, in order, with a checklist in the top right
  corner. Each step is ticked only when its effect really showed up on
  screen or its rule really fired: the ten banner styles, toasts, flashes,
  juice, every slot outcome, sound, all the characters, the donut and a 3D
  face, then fake agents for cards, NEEDS YOU, RED TO GREEN, subagents,
  context and spend milestones, how you prompt, shipping and wrecking,
  Ctrl-C, XP, achievements, the prophecy, TRIPLE KILL, the combo, the
  hottest number, the dashboard, switching fast, and a second window (effects
  following you, EMPIRE, BREAKING NEWS, CROSSOVER, the window picker). A
  failed step says why on the list. `:UpTour close` puts the list away. The
  test suite runs the same tour and fails if any step does; add a feature
  to the tour in `M.plan` (`lua/up/tour.lua`).

Afterwards the fake agents stay up: type anything into them for more.
`--demo`/`--demo2` keep their own history; `:UpDemo` inside the app doesn't
save telemetry for the rest of that run, and demo 2's high score is a
throwaway scoreboard. Banners queue by importance instead of wiping each
other out.
