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

- **Deploy**: DONE 2026-12-07 (ahead of the Dec 13–15 target) — see the
  "Testnet deployment" section at the end of this file. Deployed PUBLIC
  (no `private = true`), so the code at this path is final.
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

---

## Testnet deployment (2026-12-07, Onyx / chain ID onyx-1)

Deployed as a **public** package (no `private = true` in `gnomod.toml`), so
the code at this path is final:

```
gno.land/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern
https://latest.testnets.gno.land/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern
```

All `gnokey` calls went through the local RPC relay
(`-remote http://127.0.0.1:26657`; the relay was down at the start of this
phase and was restarted with `nohup python3 ~/.gnome-tavern/rpc_relay.py &`).

### Deploy tx

- First attempt with the recon's starting values (`-gas-wanted 5000000`,
  `-gas-fee 5000ugnot`) failed **in simulation** — gas used 71,464,570 >
  gas wanted; nothing was broadcast. Adjusted once per the simulation's own
  suggestion: `-gas-wanted 76000000`, `-gas-fee 100000ugnot`.
- **Tx hash: `lfUS5/ahJFNUI2mowR4DABCbpM99avhZdT9YKqiMaew=`**, height
  1,688,460, gas used 71,464,580, result `OK!`.
- Cost: balance 100,000,000 → 91,917,300 ugnot, i.e. **8,082,700 ugnot
  total** (100,000 gas fee + 7,982,700 storage). Note the storage portion
  settled a few blocks after the fee — a balance query immediately after
  the broadcast showed only the fee deducted.

### Live verification

- gnoweb: the URL above redirects to
  `https://onyx.testnets.gno.land:443/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern`
  and serves HTTP 200 with the rendered realm (title, oshibori line, and —
  after the interaction below — Taisho's noren all present in the HTML).
- `vm/qrender` of the home path returned (first lines):

  ```
  # 🏮 Chochin Tavern

  *A little izakaya under a red paper lantern (a chochin), at the edge of the chain. Hang your noren curtain, draw today's omikuji, keep a bottle on the shelf — and when the night peaks, the whole room closes it with one clap: an ippon-jime.*

  ❄️ *A chilled oshibori is brought to your table. Welcome in.*

  **Tonight at the tavern:** 0 noren hanging · 0 omikuji drawn · 0 rounds bought · 0 bottles on the shelf · 0 GNOT in the till
  ```

  (Chilled towel = odd day-bucket, as designed; all counts zero; the full
  page includes the noren row, bottle shelf, toasts, omikuji tally, boards
  and the how-to `gnokey` commands.)
- Tooling quirk found: `gnokey query vm/qrender` **through the relay**
  fails — the upstream closes the connection for this query ("Remote end
  closed connection without response" surfaces as a relay 502). A direct
  JSON-RPC `abci_query` (curl, proxy-aware) works; note this tm2 RPC
  expects the `data` param **base64-encoded**, not hex.

### First on-chain interaction — SignGuestbook

- The Render page's suggested `-gas-wanted 2000000` is too low on Onyx:
  simulation reported gas used 5,365,825 and aborted (nothing broadcast).
  Retried with `-gas-wanted 6000000`, `-gas-fee 10000ugnot`.
- **Tx hash: `BPgCvAT3w4iNyj0SNPwtrpbd8MYaAhJFH8UdYBTGxao=`**, height
  1,688,486, `OK!`. Args: name `Taisho`, message "Welcome in - the first
  noren is mine. Kanpai!", colour `crimson`. Total cost 336,800 ugnot
  (10,000 fee + 326,800 storage for 3,268 bytes).
- Re-render confirms it live: "**Tonight at the tavern:** 1 noren
  hanging …", noren row shows "🔴 **Taisho**
  (`g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz`)", and Top Regulars shows
  "1. **Taisho** — Newcomer (2 pts)" — the designed 2 points for a first
  noren.

### Final balance

**91,580,500 ugnot (91.5805 GNOT)** = 100 GNOT start − 8,082,700 deploy −
336,800 guestbook. The realm's till is 0 (the guestbook is free).

### Known wart for the repo/README phase

The `gnokey` commands printed by the deployed `Render` suggest
`-gas-wanted 2000000`, which under-runs on Onyx (real calls need ≈5.4M+
gas; `gnokey` simulates first and aborts, so no funds are lost, but the
commands fail as printed). The deployed realm is immutable, so the fix
belongs in the README (corrected commands) or a future v2 under a new
path.

---

## v2 redeploy (2026-12-07) — printed-command gas fix

**Reason.** The v1 realm (immutable, still live at `.../chochintavern`) prints
how-to `gnokey` commands with `-gas-fee 2000ugnot -gas-wanted 2000000`, which
under-runs on Onyx (real calls need ≈5.4M gas; `gnokey` aborts in simulation,
no funds lost, but every printed command failed as written). v2 is the same
realm redeployed at a new path with corrected printed values:

```
gno.land/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern2
https://latest.testnets.gno.land/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern2
```

### The diff (complete)

- `render.gno`: all 9 printed command lines changed
  `-gas-fee 2000ugnot -gas-wanted 2000000` → `-gas-fee 10000ugnot -gas-wanted 6000000`
  (the values that actually worked for the v1 guestbook call). No `addpkg`
  example is printed anywhere, so no deploy-gas string needed changing.
- `render.gno`: the hard-coded `pkgPath` / `baseURL` constants updated from
  `.../chochintavern` to `.../chochintavern2` — without this the printed
  commands would have called v1.
- `gnomod.toml`: module path → `.../chochintavern2`.
- Package clause renamed `chochintavern` → `chochintavern2` in all three
  `.gno` files. This was forced by the toolchain: `gno lint` (and the VM
  loader) reject a package whose name differs from the last path element
  (`gnoPackageNameMismatchError`). No logic, prices, or other text changed.

Re-verified before deploy: `gno fmt` clean, `gno lint` clean, `gno test` —
all 7 tests PASS.

### Deploy tx

- First attempt died on a transient relay 502 during simulation (nothing
  broadcast); the retry succeeded as-is.
- **Tx hash: `wY7t0I4mEHh8BDlB7WJeRbKrVOmSO67EN8zo32kyA7g=`**, height
  1,688,564, gas used 71,586,427 of 76,000,000 wanted, fee 100,000 ugnot.
- **Total cost 8,101,400 ugnot** (100,000 fee + 8,001,400 storage; the
  storage settled a few blocks after the fee, as with v1). Deployed PUBLIC,
  via the local relay (`-remote http://127.0.0.1:26657`, chain `onyx-1`).

### Verbatim-command verification (the point of the fix)

The how-to text was fetched from the **live v2 Render** (`vm/qrender` via
direct JSON-RPC; data syntax is `<pkgpath>:<path>`, base64-encoded) and the
two free commands were executed as printed. Substitutions, all forced by the
environment and none touching the gas values: key name `yourkey` → the test
key, `-remote https://rpc.onyx.testnets.gno.land:443` → the local relay
`http://127.0.0.1:26657` (this VM's `gnokey` cannot reach the public RPC
directly — TLS/proxy), the placeholder `-args` values replaced with real
ones, and `-insecure-password-stdin` added for the empty passphrase.

A second key `guest1` (`g1r3dnthj52cykaa2j80f2nupafndxmvwfy6ylt4`, backup in
`~/.gnome-tavern/guest1-backup.txt`) was created and funded with 1 GNOT from
`omusubi` — **send tx `2YjyYpUBnPJL9GD0voA2rulLlj6bccZfIuG+Y4dQIC0=`**,
height 1,688,582, fee 10,000 ugnot.

Commands as executed (gas exactly as printed):

```
gnokey maketx call -pkgpath "gno.land/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern2" -func SignGuestbook \
  -args "Yukio" -args "First night at the tavern. Kanpai!" -args "crimson" \
  -gas-fee 10000ugnot -gas-wanted 6000000 -chainid onyx-1 \
  -remote http://127.0.0.1:26657 guest1
→ OK, tx IbBycGQ4lYmeU2W3H4Zh6kQlS60z7uXqxb4HMrjRKDY=, height 1,688,587,
  gas used 5,262,841 (< 6,000,000), total cost 335,800 ugnot.

gnokey maketx call -pkgpath "gno.land/r/g1mrvvr0j2u59ssklwglrcec7cv23hpyehxpyrvz/chochintavern2" -func DrawFortune \
  -gas-fee 10000ugnot -gas-wanted 6000000 -chainid onyx-1 \
  -remote http://127.0.0.1:26657 guest1
→ OK, tx 1ZighjX1hnqPeNVtNqFQDrEmifuj4iqjHwl5gnfspe0=, height 1,688,591,
  gas used 4,954,690 (< 6,000,000), total cost 88,600 ugnot.
  (First try hit a transient relay 502 at the account-query stage, before
  broadcast; the identical retry succeeded.)
```

Re-render after both: "**Tonight at the tavern:** 1 noren hanging ·
1 omikuji drawn", noren row shows 🔴 **Yukio**, "Omikuji today: 1 drawn so
far today", the `fortunes` page tallies ×1 大凶 DAIKYOU (the guest's luck,
not ours), Top Regulars: Yukio — Newcomer (3 pts = 2 noren + 1 fortune).
The fix is proven: the printed commands now work as written.

Headroom note: the three verified calls used 4.95M / 5.26M / 5.80M gas
against the printed 6,000,000 — adequate, but the margin on the largest was
~3%. If a future v3 is ever cut, consider printing 8,000,000.

### Owner's noren re-hung on v2

Same corrected command form, key `omusubi`, args `Taisho` / "Welcome in -
the first noren is mine. Kanpai!" / `crimson`:
**tx `FAZf1y8seKclI/CHu5yDnA3ScHPODh2+ZZrHgLNvu90=`**, height 1,688,595,
gas used 5,797,542, cost 239,500 ugnot. Final render: 2 noren hanging
(Taisho + Yukio), 1 omikuji drawn; gnoweb URL serves HTTP 200 with the
rendered realm.

### Final balances

- `omusubi`: **82,229,600 ugnot (82.2296 GNOT)** — 91,580,500 start of phase
  − 8,101,400 v2 deploy − 1,010,000 guest1 funding − 239,500 Taisho noren.
- `guest1`: 575,600 ugnot (1,000,000 − 335,800 − 88,600).

v1 remains live and untouched at `.../chochintavern`; v2 supersedes it for
the submission. Submission materials should link **chochintavern2**.

## Full verbatim-command verification (2026-12-07 evening, main agent)

After the v2 redeploy, the remaining 7 printed commands were executed on live Onyx with the printed gas values (-gas-fee 10000ugnot, -gas-wanted 6000000), substituting only key name / remote (local relay) / placeholder args:
- BuyARound: OK (one earlier attempt failed pre-broadcast on a relay 502; retry OK; charged exactly once, balance-verified)
- BuyBottle: landed (broadcast response timed out; state check confirmed "Taisho's Reserve" on the shelf, 1 GNOT in the till)
- DrinkFromBottle: landed (broadcast 502; state check confirmed 10 -> 9 pours)
- BuyNomihodaiPass: OK (noren row shows the pass badge)
- SendCheer: OK (first attempt failed pre-broadcast on a relay 502)
- OpenIpponJime: OK
- JoinIpponJime (guest1): OK
Together with the redeploy agent's SignGuestbook (gas used 5,262,841) and DrawFortune (4,954,690), ALL 9 printed commands are now verified working verbatim at the printed 6,000,000. Heaviest observed call: owner's SignGuestbook 5,797,542 (~3% headroom) — README will note 8,000,000 as a comfortable alternative. Note: the 502s are this VM's relay/proxy path, not the realm; judges hitting the public RPC directly do not pass through it. Tavern state after verification: 2 noren, 1 omikuji, 1 round, 1 bottle (9 pours), 1.6 GNOT in the till, ippon-jime session opened and joined.
