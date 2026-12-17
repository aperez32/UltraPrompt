# Tactics

ULTRAPROMPT: *the perfect tool for throwaway weekend projects you never come
back to.* The mechanics casinos and mobile games use to keep people playing,
pointed at prompting, as satire. Each tactic: what it is, where it comes from,
and what it becomes here. Pairs with the events in [EVENTS.md](EVENTS.md).

Rewards are always fake (credits, XP, loot). On a subscription extra prompts
are free; on API billing they aren't, so nothing rewards spending itself and
the real spend stays visible on the cards and dashboard.

## The tactics

| # | tactic | where it comes from | in ULTRAPROMPT |
|---|---|---|---|
| 1 | **Variable-ratio rewards**: rewards at unpredictable intervals keep people acting more than predictable ones | slot machines; Skinner's reinforcement schedules; "variable rewards" in dark-pattern taxonomies [6] | the **slot machine** pulls on some prompts, not all; random banner variants; random "CRITICAL EDIT ×2" on tool calls |
| 2 | **Near misses**: two jackpot symbols and the third just off the line; arouses players *more* than wins or losses [2] | slots | near-miss pulls; "1 failed, 99 passed: SO CLOSE"; a combo that drops one prompt short |
| 3 | **Losses disguised as wins**: paying back less than the bet with full win lights and sounds; players count them as wins, more so with sound on [1][3] | multiline video slots | small slot "wins" below the bet still get lights and coins; a failed tool call gets "+5 XP FOR TRYING" |
| 4 | **Anticipation**: the last reel slows down when the first two match | slots | the third reel drags when a jackpot is possible |
| 5 | **Juice**: flash, shake, particles and sound on every action make anything feel good [4] | "Juice it or lose it" (Jonasson & Purho, GDC 2012) | window shake, hit-stop freezes, coin showers, floating "+42" numbers, a sound for every tool call |
| 6 | **Combos and multipliers with a draining timer** | arcade games, Peggle-style rising pitch | a combo meter that drains between prompts; each step plays a higher note |
| 7 | **Streaks and loss aversion**: people work to avoid losing a streak | Duolingo-style streaks; "playing by appointment" [5] | day streak at startup, "your streak ends in 2h", a streak freeze you can earn |
| 8 | **Daily login bonus** | mobile games [5] | first prompt of the day pays a bonus spin |
| 9 | **Endowed progress**: a bar that starts partly full gets finished more | loyalty cards, XP bars | XP bar that starts at 20%; levels with titles ("Prompt Intern" → "10x Vibe Lord") |
| 10 | **Achievements** with rarity | console achievements | unlock toasts for the events in EVENTS.md (first PR, marathon turn, red→green…) |
| 11 | **Loot boxes with rarity tiers and a pity timer** [6] | gacha games | a crate after some turns: common/rare/epic/legendary cosmetics (sidebar themes, banner fonts, voices); a legendary guaranteed by the 20th |
| 12 | **Celebration inflation** | social casino apps | "MEGA WIN" and "EPIC" for tiny things |
| 13 | **Fake social proof** | casino floors, live-win tickers | a ticker of invented players: "xX_vibecoder_Xx hit a JACKPOT on a CSS fix" |
| 14 | **Limited-time events and FOMO** [6] | live-service games | random "HAPPY HOUR: 2× credits for 10 minutes", weekend events |
| 15 | **No stopping cues**: no natural end point, so play continues ("the zone") | slot design, infinite feeds | after a turn ends, a suggested next prompt appears immediately |
| 16 | **Unfinished business**: incomplete progress nags | Zeigarnik effect; "87% to the next level" | on quit: "you were 3 prompts from level 5" |
| 17 | **Prestige**: reset progress for a permanent badge | idle games | **ABANDON PROJECT**: walking away from a weekend project pays a prestige star. The pitch, as a mechanic |
| 18 | **Sound asymmetry**: wins loud, losses quiet | slots [3] | coins and fanfares for wins; failures get a quiet thud |

## Sources

1. Dixon et al. 2010, losses disguised as wins and arousal: [uwaterloo.ca](https://uwaterloo.ca/reasoning-decision-making-lab/sites/default/files/uploads/files/DixFugetal_10c.pdf)
2. Dixon et al. 2011, near-misses and skin conductance: [uwaterloo.ca](https://uwaterloo.ca/reasoning-decision-making-lab/sites/default/files/uploads/files/DixHarJarFugShe_2011.pdf); review: [Springer](https://link.springer.com/article/10.1007/s10899-017-9688-0)
3. Sound makes losses feel like wins: [Waterloo news](https://uwaterloo.ca/news/node/238)
4. "Juice it or lose it" summary and techniques: [Game Developer](https://gamedeveloper.com/design/squeezing-more-juice-out-of-your-game-design-), [itch.io](https://itch.io/blog/1059831/making-a-game-feel-juicy-with-simple-effects)
5. Dark patterns in mobile games (Zagal's temporal patterns, prevalence across 1,496 games): [arXiv 2412.05039](https://arxiv.org/abs/2412.05039)
6. Variable rewards, FoMO and loot boxes as deceptive design: [arXiv 2511.17512](https://arxiv.org/html/2511.17512v1), [DiGRA](https://dl.digra.org/index.php/dl/article/download/3101/3085/3144)
