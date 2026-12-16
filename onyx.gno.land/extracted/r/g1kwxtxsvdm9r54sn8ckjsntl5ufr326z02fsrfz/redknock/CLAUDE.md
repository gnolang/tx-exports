# gno/r/redknock/ — the realm (hand-written Gno)

The judge and the record: hands out the day, replays every submitted tape with the rules package, refuses anything that does not replay to its claimed score, keeps a bounded leaderboard, renders the page. **Contract: `docs/foundations/04-realm.md`.** It holds no rules and almost no logic: the rules are `gno/p/redknock/engine`, the bookkeeping and pages are `gno/p/redknock/board` (decision 0012).

## Files

- `redknock.gno` — the API: `SubmitRun` (the only crossing function and the only writer), `Version`, `Today`, `DayInfoJSON`, `LeaderboardJSON`, `PlayerJSON`, `RunInputs`. `submit` is `SubmitRun` after the caller check, with the day passed in, so tests can choose it.
- `store.gno` — the two avl trees. Only this file reads or writes them.
- `render.gno` — `Render(path)`; `linkBase` and `clientURL` constants.
- `redknock_test.gno` — unit tests through `submit` (also run as Go by `scripts/realm-go.sh`).
- `crossing_test.gno` — the real crossing call as a user; Gno only.
- `filetests/` — end to end: a good run is recorded (z1), another realm is refused (z2), a closed day is refused (z3).

## Rules

- Every refusal panics **before the first write**, with a message starting `redknock: `. The client maps these messages; change one and you change `client/` too.
- Pages show only stored numbers, stored addresses and fixed text. Never print anything from the path unless it was found in storage.
- Getters return values or text, never pointers into storage.
- Paths use the token `namespace` until decision 0007. Nothing here is deployed without Esaiae's yes.

## Checking

The Gno toolchain is not installed in the build session. `scripts/realm-go.sh` (run by `scripts/check.sh`) compiles this realm as Go against stand-ins in `internal/gnoshim/` and runs `redknock_test.gno`. That checks the logic, not Gno itself: crossing, storage, gas and the stand-ins' fidelity stay **unverified** until `gno test ./gno/...` runs (testing 7.7).
