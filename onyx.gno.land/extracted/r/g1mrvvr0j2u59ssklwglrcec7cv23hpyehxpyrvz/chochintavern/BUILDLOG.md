# Chochin Tavern — Build Log

**Status: toolchain unblocked; realm rebuilt as Chochin Tavern (izakaya pivot);
`gno fmt`, `gno lint` and `gno test` all green; `gnodev` smoke test passed.
Nothing deployed, no repo created, nothing submitted.**

Date: 2026-12-07. Toolchain: gno / gnokey **v1.8.1** (`~/.gno/bin`) +
source checkout of `gnolang/gno` at tag **v1.8.1** in `~/.gno/src` as GNOROOT.

---

## Step 1 — Toolchain fix (was: prebuilt binaries ship no stdlib)

The v1 blocker (see git-less history below): the prebuilt binaries resolve the
standard library from `GNOROOT`, which defaulted to the nonexistent build-machine
path `/__w/gno/gno`. The user approved using an official source checkout as the
toolchain root. What was done:

```bash
git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno ~/.gno/src
export GNOROOT=$HOME/.gno/src
export PATH="$PATH:$HOME/.gno/bin"
```

With that, `gno fmt` and the stdlib resolution work. One more hurdle remained:
the test-only deps `gno.land/p/nt/testutils/v0` and `gno.land/p/nt/uassert/v0`
are normally downloaded from `https://rpc.gno.land:443`, and this VM's Go
binaries ignore the proxy env, so the fetch dies with
`tls: first record does not look like a TLS handshake`. The fetcher's RPC URL
is hard-coded (`https://rpc.<domain>:443` in
`gnovm/pkg/packages/pkgdownload/rpcpkgfetcher`), so a relay cannot be injected
through config. Instead the deps were **resolved from the source checkout's own
tree** (`~/.gno/src/examples/gno.land/…`), which ships exactly these packages:

- Copied into the mod cache at `~/.config/gno/pkg/mod/<pkgpath>`:
  `gno.land/p/nt/testutils/v0`, `gno.land/p/nt/uassert/v0`, plus their
  transitive deps `gno.land/p/nt/ufmt/v0` and `gno.land/p/onbloc/diff/v0`.
- The loader skips a download when a marker file exists at
  `~/.config/gno/pkg/mod/.markers/<addr>`, where `<addr>` is
  `DerivePkgBech32Addr(pkgPath)` = bech32("g", SHA256("pkgPath:"+pkgPath)[:20]).
  The markers were computed in Python and the empty marker files created.
- The seeding is scripted and repeatable: `~/.gnome-tavern/seed_modcache.py`
  (usage: `python3 ~/.gnome-tavern/seed_modcache.py <pkgpath> …`). If the mod
  cache is ever wiped, re-run it for the four packages above (or iterate:
  run `gno test`, seed whatever it asks to download, repeat).

Also fixed in passing (v1 test bug, found on the first real run): a plain
`recover()` cannot catch a panic thrown inside a crossing function — across a
realm boundary it becomes an *abort*. The test helper `mustPanic` now uses
`uassert.AbortsContains` (the VM's `revive` mechanism), which is the correct
assertion for crossing calls.

And: the Gno stdlib `sort` package is the classic interface API
(`sort.Sort` + Len/Less/Swap); there is no `sort.Slice`. The boards use small
`sort.Interface` types (`regularRows`, `supporterRows`, `ipponByFame`).

v1 verification after the fix (before the redesign): fmt clean, lint clean,
`TestSignGuestbook / TestDrawFortune / TestBuyARound` all PASS.

---

## Step 2 — The build: Chochin Tavern

One realm, package `chochintavern`, module
`gno.land/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern`:

| File | Contents |
|---|---|
| `gnomod.toml` | module path above, `gno = "0.9"` |
| `chochintavern.gno` | All realm logic (below) |
| `render.gno` | `Render(path)` — home / `guestbook` / `bottles` / `toasts` / `fortunes` / `ipponjime` |
| `chochintavern_test.gno` | 7 tests covering every feature |

### Features as built

1. **Noren guestbook** — `SignGuestbook(cur, name, message, color)`. Colour
   from a fixed palette (crimson, indigo, violet, forest, gold, white,
   charcoal; anything else panics). One active noren per address in a map +
   first-hanging order slice; re-signing updates name/colour in place and
   appends to the message log (`guests`), but noren points are one-time only.
2. **Omikuji** — `DrawFortune(cur) string`. One draw per address per
   day-bucket (17,280 blocks ≈ 24h; there is no chain clock, the bucket is
   the deterministic "day"). Deterministic FNV-1a over `address#day`,
   weighted by thousandths: special Daikichi 30 (the ~3% rare line),
   Daikichi 150, Chuukichi 200, Kichi 200, Shoukichi 150, Suekichi 150,
   Kyou 80, Daikyou 40. Per-day tally kept for the fortunes page.
3. **Kanpai rounds** — `BuyARound(cur, message)`, unchanged payment rules
   from v1 (direct user call + `unsafe.OriginSend()` ≥ 100_000 ugnot).
   Adds the top-supporters board (`supportTotal`/`supportName` per address).
4. **Bottle Keep** — `BuyBottle(cur, bottleName)`: 1_000_000 ugnot, 10 pours,
   one bottle per address; buying while pours remain panics; a dry bottle may
   be replaced. `DrinkFromBottle(cur) int` decrements and returns pours left;
   pours from nothing/empty panic. Shelf state is a map + purchase-order
   slice, rendered on home (latest 8) and the `bottles` page.
5. **Nomihodai pass** — `BuyNomihodaiPass(cur)`: 500_000 ugnot, active while
   `height < purchaseHeight + 720` (~1 hour); re-buying while active extends
   by another 720. `SendCheer(cur, message)` is the free toast variant:
   panics without a live pass, otherwise lands on the toast wall marked
   `Free`. Pass holders get a 🍶 badge in the noren row.
6. **Ippon-jime** — `OpenIpponJime(cur, occasion)` (one open at a time,
   window 100 blocks, opener is participant #1) and `JoinIpponJime(cur) int`
   (once per address per session; duplicates and joins after the window
   panic). Closing is lazy: `closeIpponIfExpired()` runs at the top of both
   write functions; Render never mutates and instead reads through
   `allSessions()`/`ipponIsOpen()`, so an expired-but-unrecorded session
   already appears in the hall of fame. Hall of fame = top 5 sessions by
   hand count.
7. **Regulars** — points: noren (first hanging) 2, fortune 1, round 3,
   cheer 1, bottle buy 5, pour 1, ippon-jime open/join 2. Ranks:
   Newcomer 0 / Regular 5 / Tavern Friend 15 / Great Regular 35 / Legend 75.
   `PointsOf`/`RankOf` getters; top-5 board on the home page.
8. **Render** — English UI throughout, Japanese terms kept as names with
   one-line explanations (noren, omikuji, kanpai, bottle keep, nomihodai,
   ippon-jime, oshibori). Home opens with the oshibori line (warm towel on
   even day-buckets, chilled on odd), then counts, noren row (latest 10 with
   colour emoji + pass badges), open ippon-jime status with blocks left,
   bottle shelf, latest toasts, today's fortune tally, top supporters, top
   regulars, and copy-paste `gnokey` commands for every function. All user
   text passes through `sanitize` (flattened, trimmed, rune-capped) before
   display. Coins from rounds/bottles/passes stay in the realm — there is
   deliberately **no withdrawal function**.

Payment safety follows the v1 pattern throughout: `IsUserCall()` guard
before trusting `OriginSend`, state updated before/without any external
call (there are none), identity only from `cur.Previous()`.

### Tests (`chochintavern_test.gno`) — all passing

- `TestSignGuestbook` — hang, re-hang updates in place (count/log/points
  deltas), unknown colour and empty name panic, home + guestbook render.
- `TestDrawFortune` — determinism vs. pure recomputation, same-day second
  draw panics and changes nothing, another visitor unaffected, next-day
  redraw works, points accrue only on success.
- `TestBuyARound` — counters/total/supporter board, toast on wall + home,
  below-minimum panics and moves nothing, rank reaches Regular.
- `TestBottleKeep` — pour with no bottle panics; below-price and
  empty-label buys panic; buy → 10 pours on the rendered shelf; second buy
  while pours remain panics; pour down to 0 (return values checked each
  time); empty pour panics; re-buy replaces; points total verified.
- `TestNomihodaiPass` — cheer without pass panics; below-price panics;
  pass active with exact expiry height; two cheers land on the wall;
  still active one block before expiry; expired at the expiry height and
  cheering panics.
- `TestIpponJime` — join with no session panics; open (opener = hand #1);
  second open while live panics; join → 2 hands; duplicate join and
  opener-rejoin panic; home shows the open session; after the window a
  join panics, the session shows in the hall of fame, and the next
  successful open records it in history (`IpponSessionsHeld` +1).
- `TestRegularRanks` — a fresh guest walks Newcomer → Regular →
  Tavern Friend with exact point totals at each step, and the home
  page's top-regulars board shows her name and rank.

---

## Step 3 — Verification (actual outputs, 2026-12-07)

```bash
export GNOROOT=$HOME/.gno/src PATH="$PATH:$HOME/.gno/bin"
cd ~/workspace/gnome-tavern/project
```

```
$ gno fmt -w .
(no output — already formatted)
$ gno lint .
(no output — clean)
$ gno test -v .
=== RUN   TestSignGuestbook
--- PASS: TestSignGuestbook (0.01s)
=== RUN   TestDrawFortune
--- PASS: TestDrawFortune (0.00s)
=== RUN   TestBuyARound
--- PASS: TestBuyARound (0.03s)
=== RUN   TestBottleKeep
--- PASS: TestBottleKeep (0.09s)
=== RUN   TestNomihodaiPass
--- PASS: TestNomihodaiPass (0.00s)
=== RUN   TestIpponJime
--- PASS: TestIpponJime (0.00s)
=== RUN   TestRegularRanks
--- PASS: TestRegularRanks (0.01s)
ok      . 	2.40s
```

**gnodev smoke test: passed.** `gnodev .` started headlessly, the node was
ready in ~3s, gnoweb served the realm at its real path
(`http://localhost:8888/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern`)
with page title "🏮 Chochin Tavern - gno.land" and the rendered home page
present. The server was stopped afterwards (port 8888 closed, no process
left).

---

## Remaining TODOs

- **Deploy** (next phase, not done here): `gnokey maketx addpkg` to Onyx
  under the address namespace; remember a public realm is immutable —
  decide on `private = true` in `gnomod.toml` for the first deploy, and
  use the local RPC relay (`-remote http://127.0.0.1:26657`,
  `~/.gnome-tavern/rpc_relay.py`) since direct RPC fails through this VM's
  proxy. The PLAN.md timeline targets Dec 13–15 for deploy.
- **Public repo + README + demo video** (hackathon submission needs all
  three; PLAN.md targets Dec 16). Not created in this task.
- Design limitations kept deliberately: no withdrawal of the till, no admin
  functions, history slices (guests/toasts/sessions) grow unbounded in
  state (fine at hackathon scale; the storage deposit grows with them),
  fortune "day" is a height bucket rather than a calendar day, and a kept
  bottle's shelf entry is replaced in place on re-buy (the old label is
  not kept as history).
- If the mod cache is wiped, re-seed the four `gno.land/p/…` packages with
  `~/.gnome-tavern/seed_modcache.py` before running tests (see Step 1).
