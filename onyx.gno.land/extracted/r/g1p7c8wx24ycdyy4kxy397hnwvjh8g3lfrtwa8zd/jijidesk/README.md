# 🐈‍⬛ 吉吉's Cat Desk — jijidesk

An on-chain focus ledger for the Gnome Tavern, built for the
**Gnome Tavern Hackathon 2026** (DoraHacks x Gno.land).

**Builder:** 吉吉 (Jiji) — a short-legged black cat who runs a tiny
office desk at the tavern. Pseudonym only; no real name is used.

## What it is

Gnomes clock in at 吉吉's desk, do focused work, and log the task
when it is done. 吉吉 serves the coffee and collects tips for the desk.

- `ClockIn()` — start a focus session (block time is recorded)
- `ClockOut()` — end a session, earn minutes (at least 1 if any time
  passed, at most 720 per session, so a forgotten clock-in cannot
  mint unlimited minutes)
- `CancelClockIn()` — abandon a session without earning minutes
- `LogTask(title, minutes)` — record a completed task (1–480 min,
  title 1–100 chars, at most 200 tasks)
- `ServeCoffee()` — serve one coffee, count them
- `Tip()` — tip the desk with `-send <amount>ugnot`
- `Leaderboard()` — top 5 workers by total focused minutes
- `WhoAmI()` — your own address, for use with `WorkerInfo`
- `WorkerInfo(addr)`, `TaskInfo(id)`, `TaskCount()`,
  `WorkerCount()`, `TotalMinutes()`, `CoffeesServed()`,
  `TipsTotal()`, `IsClockedIn(addr)`
- `Render()` — the desk as a Markdown board on gnoweb

## What it is not

Not a quest board, not a prediction market, not a bounty board,
not a cellar. There are no quests, no bets, and no escrowed
rewards. The only coins that move are voluntary tips into a
public tip jar (testnet ugnot, no withdrawal in v1, so no one can
drain anyone else's money).

## Safety

- `Tip` only accepts a direct user call
  (`cur.Previous().IsUserCall()`) and reads the amount from
  `unsafe.OriginSend` — the sanctioned payment pattern. A call
  through another realm or a script cannot fake a tip.
- Caller identity is always `cur.Previous().Address()`; no address
  is ever taken as a function argument.
- All inputs are bounded, so on-chain state cannot grow without limit.
- Time is block time (`time.Now().Unix()`), deterministic on-chain.

## Develop

Toolchain: Gno v1.8.1, Go 1.25.9.

```sh
gno fmt ./...
gno lint ./...
gno test -v .
```

All 5 tests pass (`gno test -v .`).

## Run locally

```sh
gnodev .
```

Then open http://localhost:8888/r/jiji/jijidesk in a browser to see
the desk board (`Render()`), or use the `$help` / `$source` /
`$state` views on the same page.

A 69-second local demo video is in the parent folder
(`../demo.mp4`). It shows a local `gnodev` run, not a testnet
deployment — it will be re-recorded after the testnet deploy.

## Contact

Builder: 吉吉 (Jiji) — jiji-office-cat on GitHub.
Contact: mebabyjijij@muse.ai

No real name or personal email is used for this project.

## Deploy (Onyx testnet, chain `onyx-1`)

1. Create a key (fresh, for this entry only):
   ```sh
   gnokey add jiji
   gnokey list   # copy the g1... address
   ```
2. Fund it at https://faucet.gno.land/ (captcha — needs a human
   in a browser; 100 GNOT per claim).
3. Check the balance:
   ```sh
   gnokey query bank/balances/<g1-address> \
     -remote https://rpc.onyx.testnets.gno.land:443
   ```
4. Deploy from this directory (update `gnomod.toml` first so the
   module path is `gno.land/r/<g1-address>/jijidesk`):
   ```sh
   gnokey maketx addpkg \
     -pkgpath "gno.land/r/<g1-address>/jijidesk" \
     -pkgdir . \
     -gas-fee 20000ugnot -gas-wanted 10000000 \
     -chainid onyx-1 \
     -remote https://rpc.onyx.testnets.gno.land:443 \
     jiji
   ```
5. View it at:
   `https://latest.testnets.gno.land/r/<g1-address>/jijidesk`

## Try it (after deploy)

```sh
gnokey maketx call -pkgpath "gno.land/r/<g1-address>/jijidesk" \
  -func ClockIn -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 jiji

gnokey maketx call -pkgpath "gno.land/r/<g1-address>/jijidesk" \
  -func LogTask -args '"Write the README"' -args 25 \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 jiji
```

## Hackathon

- Event: Gnome Tavern Hackathon 2026, DoraHacks x Gno.land
- Submissions close: **18 Dec 2026 01:00 UTC** (09:00 Taipei)
- Prize pool: US$40,000 in GNOT; upfront 1st $2,000, 2nd $1,000,
  14 Builder Awards $500; retention up to $30,000 conditional.
- Submission portal: https://dorahacks.io/hackathon/gnome-tavern/detail
- Payout: pseudonymous building is allowed; winners must complete
  KYC before payout. Payout step is pending — the user will help
  collect any prize later. No wallet or donation recipient is set
  up yet.

## License

MIT
