# ARENA FANTASY — Realm progress log (realm builder)

## 2026-11-29 ~16:30 WIB — realm built, tests green
- Read TASKS.md contract, quester realm + tests + DEPLOY-NOTES.md as the pattern.
- Verified payment/caller APIs from gno stdlib source (not assumed):
  `chain/runtime/unsafe.OriginSend()` + `cur.Previous().IsUserCall()`
  (IsUserCall only, never IsUser, per docs/resources/effective-gno.md
  and gnovm AGENTS.md; `maketx run` ephemeral realms can pre-consume
  the origin-send envelope).
- Built `realm/` package `arena`: `arena.gno` (chars, register, deck,
  shop, upgrade, skill, lock, render, leaderboard), `battle.gno`
  (battle state, AI, damage, XP), `arena_test.gno`,
  `filetests/z0_arena_filetest.gno`, `gnomod.toml`.
- Tests: `gno test -v .` from a copy in the gno checkout
  (examples/gno.land/r/arena, deleted after the run): **40 PASS,
  0 FAIL** — 39 unit tests + 1 filetest. Filetest proves the tx-origin
  path end to end: Register, SetDeck, BuyCard (5 GNOT), UpgradeCard,
  UnlockSkill, LockGNOT 10 GNOT at height 1000 (unlock 1700),
  UnlockGNOT at 1700 (alice balance 100M -> 110M, realm 0), full
  battle won in 58 turns, normal win +40 XP.
- Contract deviation (1, deliberate, documented in docs/GAME_DESIGN.md):
  Render has no tx caller, so player-specific views take the address
  as a path suffix (`Render("<addr>")`, `Render("cards/<addr>")`,
  `Render("deck/<addr>")`, `Render("battle/<addr>")`,
  `Render("lock/<addr>")`). Bare `Render("")` is the lobby overview.
  Bare `cards`/`deck`/`battle`/`lock` return every player's data in
  the same exact line formats. `shop` and `leaderboard` are global
  and exactly per contract.
- Design choices (all documented in docs/GAME_DESIGN.md): skill costs
  1 energy; reserves enter at full HP; one BattleAction = one full
  turn (player act + AI answer, turn counter +1), so a duplicate
  action in the same turn cannot be submitted; level-up threshold is
  level*100 XP with leftovers carried over.

## Deploy — pending (next step)
- Target: gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/arena,
  gas-wanted 76M, `-simulate skip`, shim + hosts mount per shell.
- Balance re-verify before deploying; stop if below ~90 GNOT.
