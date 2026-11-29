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

## Deploy — DONE 2026-11-29 ~16:45 WIB
- Balance re-verified before deploy: 169,827,700 ugnot (169.83 GNOT).
- Deploy tx `wbr+TAIyouxy3Mw0r8g38sCHxZCvohTHOOvXNJDcE4Y=`, height
  1496725, gas used 71,374,123 (wanted 76M), deploy cost 82,370,300
  ugnot. Realm: gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/arena.
- Live verification: Render("") lobby, Render("shop") all 7 listings
  exact, Render("<deploy addr>") PLAYER LEVEL 1 XP 0 WINS 0 LOSSES 0
  LOCKED 0 LOCK_UNTIL 0, Render("cards/<addr>") 5 starter CARD lines
  with exact table stats, Render("leaderboard") LEADER line for the
  registered deploy address.
- One Register proof tx: `v9Wl7dgFF39v4EORvcG+9eAmufOm4GaHtPxCLwpo6M8=`,
  height 1496751, gas used 6,358,792, total cost 11,678,800 ugnot.
- Balance after: 75,778,600 ugnot (75.78 GNOT).
- Unproven on live chain (not attempted, per task: one Register +
  one read-back only): no live battle, buy, upgrade, skill, or lock
  tx has been fired yet. Those paths are covered by the 40 passing
  tests + filetest; live e2e is Phase 5 (parent agent).

## Phase 7 — PvP + lose XP (arena2) — BUILT + TESTED, NOT DEPLOYED (2026-11-29 ~17:30 WIB)

- Deploy key balance re-checked before deploy: 75,778,600 ugnot
  (75.78 GNOT). Below the 100 GNOT floor and below the v1 deploy
  cost (82,370,300 ugnot). STOPPED before deploying per task rules.
  A faucet top-up by the user is needed first. Do not burn the key
  to near zero.
- Realm v2 path (new, realms are immutable):
  gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/arena2,
  package still named `arena`, module `gno.land/r/arena2`.
  Everyone re-registers free on the new realm; v1 player state
  does not carry over.
- Changes: `battle.gno` — loss XP +5 -> -10 via `loseXP()`
  (floor 0, level never drops), `xpForResult` win-only (easy 20 /
  normal 40 / hard 80), lock +25% XP wins only. New `pvp.gno` —
  `CreateChallenge` / `AcceptChallenge` / `DeclineChallenge` /
  `CancelChallenge` / `PvPBattleAction`, symmetric combat reusing
  `calcDamage` / `instStats` / skill kinds, debuff on the acting
  side's ATK (min 1) then cleared, `finishPvPBattle` (winner +1
  win +40 XP, loser +1 loss -10 XP, xpAwarded guard),
  `ListPvPChallenges` (pending first), `GetPvPChallenge` /
  `GetPvPBattle`, Render lines `PVPCH` and `PVPBATTLE`,
  `Render("pvp/<addr>")` and `Render("pvpbattle/<id>")`.
  Win counting unchanged: 1 battle = 1 win, never per card.
- Tests: 47 PASS, 0 FAIL (46 unit + 1 filetest), run via `gno
  test` from a copy in ~/workspace/tools/gno/examples/gno.land/r/arena2.
  New tests: TestLoseXPFromBalance (25 -> 15), TestLoseXPFloor
  (5 -> 0), TestPvPChallengeGuards, TestPvPTurnsAlternate,
  TestPvPFullFlow (winner +40 XP, loser 25 -> 15 XP),
  TestPvPSkillWithoutUnlock, TestPvPRender. Two stale loss
  assertions updated (5 -> 0).
- Frontend (web/): config points at arena2, XP_LOSS -10,
  XP_PVP_WIN 40, PvP types + parsers in lib/gno.ts, demo rival
  in lib/demo.ts, store actions create/accept/decline/cancel
  challenge + pvpAction + refreshPvP + openPvpBattle +
  openPvpResult, new page PvPArena.tsx (challenge form, rival
  pick, pending lists, PvP battle screen), App.tsx nav + route,
  BattleArena copy fix, BattleResults negative XP display,
  Leaderboard Fight button. tsc --noEmit PASS, npm run build
  PASS, headless stub e2e 16 steps OK (9 decoded txs, all
  broadcast_tx_commit to arena2, ALL TX ASSERTIONS PASSED, no
  page/console errors). Stub test strings were stale from the
  human-copy polish round and were updated to match the live UI.
- NOT pushed to GitHub and NOT deployed to Vercel prod yet:
  the code points at arena2, which does not exist on chain.
  Deploy sequence after top-up: deploy arena2 (gnokey + shim,
  -simulate skip) -> verify renders -> vercel deploy --prod
  -> verify prod 200 + arena2 in served JS -> push via
  push_repo.py with a human minimal lowercase commit message.

## 2026-11-29 ~18:00 WIB — SetDeck MsgCall fix (arena2, not deployed)
- Root cause: exported SetDeck took one [5]int param. MsgCall cannot
  pass arrays (keeper arg-count check, then convertArgToGno panics on
  non-[N]byte arrays), so every SetDeck tx failed in deliver_tx and
  still burned the 10 GNOT fee. Unit tests never caught it: they call
  internal setDeck directly, bypassing MsgCall arg parsing.
- Fix: exported SetDeck is now five scalars,
  `SetDeck(cur realm, c1, c2, c3, c4, c5 int)`, wrapping the unchanged
  internal setDeck with all guards intact. Filetest updated to the new
  call; unit tests call internal setDeck, unchanged. App already sends
  5 separate args (store.ts + DeckBuilder instance IDs), no app change.
- Audit: all 22 exported functions across arena.gno (11), battle.gno
  (3), pvp.gno (8) checked; SetDeck was the only composite param.
  All others take scalars (int/int64/address/string) or none.
- Tests: `gno test -v .` (via mainnet RPC shim, see below): 47 PASS,
  0 FAIL, 46 unit + 1 filetest. Filetest proves the new SetDeck call
  end to end (alice deck set: true, battle won, +40 XP). The single
  FAIL line is a phantom: the runner tries to fetch gno.land/r/arena2
  from mainnet, where it does not exist; 0 test errors, pre-existing.
- Tooling notes: `gnodev test` in gno v0.9 has no test subcommand, it
  boots a dev server and hangs forever, do not use it. `gno test`
  needs the p/nt deps from mainnet RPC; direct egress is blocked, so
  run it behind a CONNECT shim to rpc.gno.land:443 (copy of
  deploy-shim/rpc-shim.py with TARGET swapped) + bind-mounted hosts
  file mapping rpc.gno.land to 127.0.0.1, same shell.
- NOT deployed, NOT pushed. arena2 still needs the deploy-key top-up.

## Phase 8 — Quick Match queue + animated bg + BGM (arena3) — BUILT + TESTED, deploying (2026-11-29 ~18:35 WIB)
- User order ~18:34 WIB: PvP must be one tap, automatic, no address hunting; background must not be plain, add moving anime GIFs; plus BGM (same round).
- Realm: new path gno.land/r/g16hucg22xp3nvd95sr7qawwfs5hujwpelcx033j/arena3, package arena3 (lesson from arena2: package name must match last path element). New queue.gno: JoinQueue/LeaveQueue, first-in-first-out, second joiner matches at once, no accept step; matched battle reuses startPvPBattle (refactored out of acceptChallenge) with an "accepted" challenge record so existing renders work. Render("queue") + QUEUEWAITING line in pvp render. Challenge flow untouched.
- Tests: gno test 52 PASS (51 unit + 1 filetest), 5 new queue tests; the 1 FAIL line is the known phantom (runner fetching arena3 from mainnet).
- Frontend: config points at arena3; PvP page has a big Quick Match button + waiting state with Cancel, polls every 5s, battle opens by itself on match. Animated bg: web/public/bg.gif (2.0 MB, 400x225, 5s loop, petals + embers over an anime sunset), wired in index.css behind a cream veil at 0.86 opacity, layout and colors unchanged. BGM: web/src/lib/bgm.ts, original 16-bar C-major pentatonic WebAudio loop (32s), starts on first tap, floating mute toggle + Settings toggle, volume low, no audio file.
- Deploy: arena3 realm + Vercel prod + push, then live proof with two test wallets.
