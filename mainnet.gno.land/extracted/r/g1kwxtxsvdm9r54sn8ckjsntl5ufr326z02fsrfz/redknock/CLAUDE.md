# gno/r/redknock/ — the realm (hand-written Gno)

The judge and the record: hands out the day, replays every submitted tape with the rules package, refuses anything that does not replay to its claimed score, keeps a bounded leaderboard, renders the page. **Contract: `docs/foundations/04-realm.md`.** It holds no rules and almost no logic: the rules are `gno/p/redknock/engine`, the bookkeeping and pages are `gno/p/redknock/board` (decision 0012).

## Files

- `redknock.gno` — the API. Crossing functions (the only writers): `SubmitRun` for a run of up to `PartTicks` ticks, and `StartRun`, `FinishRun`, `CancelRun` for a longer run saved in two parts (realm spec 4.12). Reads: `PartTicks`, `PendingJSON`, `Version`, `Today`, `DayInfoJSON`, `LeaderboardJSON`, `PlayerJSON`, `RunInputs`. `submit`, `start` and `finish` are the crossing functions after the caller check, with the day passed in, so tests can choose it.
- `store.gno` — the avl trees: days, players, waiting runs and their expiry index. Only this file reads or writes them.
- `render.gno` — `Render(path)`; `linkBase` and `clientURL` constants.
- `redknock_test.gno` — unit tests through `submit` (also run as Go by `scripts/realm-go.sh`).
- `twopart_test.gno` — unit tests of the two-part save through `start` and `finish`.
- `crossing_test.gno` — the real crossing call as a user; Gno only.
- `filetests/` — end to end: a good run is recorded (z1), another realm is refused (z2), a closed day is refused (z3), a saved run emits exactly one event (z4), a long run saves in two crossing calls (z5), and a finish with nothing waiting is refused (z6).

## Rules

- Every refusal panics **before the first write**, with a message starting `redknock: `. The client maps these messages; change one and you change `client/` too.
- Pages show only stored numbers, stored addresses and fixed text. Never print anything from the path unless it was found in storage.
- Getters return values or text, never pointers into storage.
- Paths use the token `namespace` until decision 0007. Nothing here is deployed without Esaiae's yes.

## Checking

`scripts/gno-test.sh` runs `gno test` on every package offline; `scripts/tx-gas.sh` saves real runs on gno's in-memory node for gas and storage across transactions. Where gno is not installed, `scripts/realm-go.sh` (run by `scripts/check.sh`) compiles the realm as Go against stand-ins in `internal/gnoshim/` and runs `redknock_test.gno`. That checks the logic, not Gno itself: crossing, storage, gas and the stand-ins' fidelity stay **unverified** until `gno test ./gno/...` runs (testing 7.7).
