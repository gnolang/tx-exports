# Arisan Circle — Demo Video Script & Shot List

Target: **≤ 3 minutes**, screen recording + voiceover (phone or desktop).
Record AFTER the Onyx deployment is live so the demo shows the real
testnet realm. If deployment is still blocked when recording, record the
local `gnodev` version instead and say so honestly in the video and in
the submission ("local devnet shown; testnet deploy pending faucet").

## Prep (before recording)

- [ ] Realm deployed on Onyx; open
      `https://onyx.testnets.gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle`
      and confirm the page renders.
- [ ] Three funded testnet wallets ready (Adena or gnokey keys):
      organizer + 2 members, each with ≥ 2 test-GNOT
      (faucet: https://faucet.gno.land/ → Onyx).
      Tip: fund the organizer from the faucet, then `gnokey maketx send`
      2 GNOT to each member so only one captcha is needed.
- [ ] Terminal ready with the commands below pre-typed in a text file
      for copy-paste (no live typing of long addresses).
- [ ] Browser zoom ~110%, notifications off, one clean window.

Demo parameters: circle name `Keluarga`, contribution **0.5 GNOT**
(500000 ugnot), 3 members → pot **1.5 GNOT** per round, 3 rounds.
Show round 1 in full, then fast-forward rounds 2–3.

## Script

### 0:00–0:20 — Hook (face cam or title card + voiceover)

> "This is Arisan Circle. An arisan is a rotating savings club: everyone
> puts in the same amount each round, and each round one member takes
> the whole pot, until everyone has won once. Normally you trust an
> organizer to hold the money and run the draw. Here, a Gno realm does
> both."

Shot: title card "Arisan Circle — on-chain rotating savings on Gno.land",
then cut to the realm page.

### 0:20–0:45 — The realm page (browser)

> "This is the live realm on the Onyx testnet. The page lists every
> circle, its members, contribution, pot, and round — all rendered by
> the realm itself, no frontend server."

Shot: realm home page; scroll the circles table; point at realm balance.

### 0:45–1:20 — Create + join + start (terminal / Actions tab)

> "The organizer creates a circle: half a GNOT per round, up to five
> members. Two friends join. When the organizer starts the circle,
> membership locks and the draw seed is fixed — from that moment nobody,
> including the organizer, can change who wins which round."

Shots (each tx confirmed on screen):
1. `CreateCircle("Keluarga", 500000, 5)` as organizer.
2. `JoinCircle(1)` as member 2, then member 3.
3. `StartCircle(1)` as organizer.
4. Refresh circle page: 3 members, status active, round 1/3, 0/3 paid.

### 1:20–2:00 — Contribute + draw (the money moment)

> "Every member contributes exactly half a GNOT — the realm rejects the
> wrong amount, double payments, and non-members. The pot sits in the
> realm, not with the organizer. Once everyone has paid, anyone can
> trigger the draw…"

Shots:
1. `Contribute(1)` with `-send 500000ugnot` from each of the 3 wallets;
   refresh page after each: paid count 1/3 → 2/3 → 3/3, realm balance
   1.5 GNOT.
2. `DrawWinner(1)` from a non-organizer wallet (proves caller can't rig).
3. Refresh: winner recorded, payout 1.5 GNOT, round 2/3, paid reset.
   Show winner wallet balance increased.

### 2:00–2:30 — Fast-forward to finished + honesty note

> "Rounds two and three repeat the same flow. Every member wins exactly
> once — here's the finished circle with all three winners and payouts.
> One honest trade-off: the draw order is deterministic from the seed
> fixed at start, so it's provably unriggable, but also computable in
> advance. And if someone stops paying, the organizer can cancel and
> the current round is refunded automatically."

Shots: sped-up (4x) contribute+draw for rounds 2–3; final circle page
with 3 winners; briefly show `gno test . -v` output: 14 tests pass.

### 2:30–3:00 — Close

> "Arisan Circle: a real savings tradition, run by realm code instead of
> trust. Code, tests, and deployment instructions are in the GitHub repo
> linked below. Thanks for watching!"

Shot: repo page (github.com/wenwijaya/arisan-circle) + realm page side
by side; end card with both links.

## Commands cheat sheet (Onyx)

```sh
PKG="gno.land/r/g1q8jpn8k3qtm38nwv6430kqpfkvkqjdjv9fj28d/arisancircle"
RPC="https://rpc.onyx.testnets.gno.land:443"
# organizer
gnokey maketx call -pkgpath "$PKG" -func CreateCircle -args "Keluarga" -args 500000 -args 5 \
  -gas-fee 100000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote "$RPC" <organizer-key>
# member 2 / member 3
gnokey maketx call -pkgpath "$PKG" -func JoinCircle -args 1 \
  -gas-fee 100000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote "$RPC" <member-key>
# organizer
gnokey maketx call -pkgpath "$PKG" -func StartCircle -args 1 \
  -gas-fee 100000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote "$RPC" <organizer-key>
# each member
gnokey maketx call -pkgpath "$PKG" -func Contribute -args 1 -send 500000ugnot \
  -gas-fee 100000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote "$RPC" <member-key>
# anyone
gnokey maketx call -pkgpath "$PKG" -func DrawWinner -args 1 \
  -gas-fee 100000ugnot -gas-wanted 2000000 -chainid onyx-1 -remote "$RPC" <any-key>
```

Adjust the circle id if it is not the first circle on the realm.
Alternatively use the gnoweb **Actions** tab with the Adena wallet —
visually nicer for video; keep the terminal as backup.

## Upload checklist

- [ ] Video ≤ 3 min, public (YouTube unlisted/public link).
- [ ] Title: `Arisan Circle — On-chain Rotating Savings on Gno.land (Gnome Tavern Hackathon)`
- [ ] Description: repo link + realm link + one-line summary.
- [ ] Paste the video link into SUBMISSION.md placeholders before
      submitting on DoraHacks (deadline 18 Dec 2026 08:00 WIB).
