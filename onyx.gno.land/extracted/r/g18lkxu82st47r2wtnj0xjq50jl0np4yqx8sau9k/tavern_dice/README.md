# 🎲 Tavern Dice

A small on-chain tavern dice game on **Gno.land testnet**, built for the
[GNOME Tavern Hackathon](https://dorahacks.io/hackathon/gnome-tavern/detail)
($40,000 GNOT total: $10,000 upfront + up to $30,000 Builder Retention).

> **Status: local build complete, tests green. Not yet deployed.**
> Deploy needs testnet GNOT from the faucet (hCaptcha step, see below).

## How to play

1. The tavern keeper funds the house bankroll (`FundHouse`). The house must
   hold at least **50 GNOT** before anyone can play.
2. A player deposits testnet GNOT (`Deposit`). The deposit becomes their
   tavern balance.
3. The player calls `Roll` with a bet and a guess from **1 to 6**.
4. A six-sided die is drawn on-chain. Match the guess and win **5x your bet**
   (stake included); miss and the bet goes to the house.
5. Winnings stay as tavern balance until the player calls `Withdraw`.

## Rules & economics

| Item | Value |
|---|---|
| Currency | GNOT (testnet), 1 GNOT = 1,000,000 ugnot |
| Minimum bet | 1 GNOT |
| Maximum bet | House funds / 50 (one win can never take more than 10% of the house) |
| Win payout | 5x the bet (stake included) |
| Expected return | 5/6 per bet ≈ 16.7% house edge |
| Recent rolls kept | Last 20 |
| Leaderboard | Top 10 by total winnings |

The die is drawn from block time + an incrementing nonce + the caller's
address. That is honest for a testnet tavern game, but **not** suitable for
high-stakes play — a miner/validator could influence block time.

## Project layout

```
tavern-dice/
├── gnomod.toml            # realm module: gno.land/r/tavern-dice
├── tavern_dice.gno        # the realm (game logic + Render)
├── tavern_dice_test.gno   # gno tests: full round, win path, validation, leaderboard
├── web/                   # static frontend (info + gnokey commands + realm links)
│   ├── index.html
│   ├── style.css
│   └── app.js
├── LICENSE
└── README.md
```

## Realm functions

Keeper (the deployer is the keeper):

- `FundHouse()` — send testnet GNOT to fund the house bankroll.
- `WithdrawHouse(amount)` — keeper only; `amount <= 0` withdraws everything.

Players:

- `Deposit()` — send testnet GNOT, credited to your tavern balance.
- `Roll(bet, guess)` — bet ugnot from your balance on a guess 1..6.
  Returns the die result and the payout (0 on a miss).
- `Withdraw(amount)` — send balance back to your own address;
  `amount <= 0` withdraws everything.

Views (free, no transaction):

- `Balance(addr)`, `HouseFunds()`, `Owner()`, `MinBet()`, `MaxBet()`
- `Stats(addr)`, `RecentRolls()`, `Leaderboard()`, `Totals()`
- `Render(path)` — the tavern table as markdown on gnoweb.

Security notes:

- Only direct user calls (`cur.Previous().IsUserCall()`) may move funds,
  paired with the `OriginSend` amount check — an intermediate realm or a
  user-run ephemeral realm cannot spend someone else's deposit
  (see `docs/resources/effective-gno.md`, "Verifying inbound Coin payments").
- The maximum bet is capped so a single win can never take more than 10%
  of the house bankroll.
- No admin backdoor: the keeper can only withdraw house funds, never
  player balances.

## Run the tests locally

Requires the Gno toolchain (`gno` v1.8.1) and the Gno stdlib sources
(the prebuilt `gno` binary looks for stdlib at its build-time path, so
point it at a local copy):

```bash
export PATH="$HOME/workspace/tools/gno/bin:$PATH"
export GNOROOT="$HOME/.gno/src"   # gnolang/gno v1.8.1 sources
gno test -v -root-dir "$GNOROOT" .
```

All 9 tests pass, including a full funded round (deposit → roll → balance
and stats checks), a predicted winning roll (5x payout end to end),
validation panics (bad guess, bet below minimum, bet above maximum,
rolling with no balance), a 60-draw die range check, leaderboard ordering,
and the `Render` output.

## Deploy to testnet (needs the user)

The deploy itself is a normal `gnokey` flow, but two steps need the user
in a browser:

1. **Faucet (user step):** claim testnet GNOT at
   <https://faucet.gno.land/> — it requires an hCaptcha, which cannot be
   done from this VM. Claim at least **100 GNOT** (50+ for the house,
   the rest for play and gas).
2. **Key (user step):** create a deploy key with `gnokey add tavernkeeper`
   and keep its mnemonic private. Never share it with anyone, including
   agents. Fund that address from the faucet.

Then, from this repo:

```bash
export PATH="$HOME/workspace/tools/gno/bin:$PATH"
# 1. Deploy the realm (replace <keeper-address> with the gnokey address)
gnokey maketx addpkg \
  --pkgpath "gno.land/r/<keeper-address>/tavern-dice" \
  --pkgdir . \
  --deposit 10000000ugnot \
  --gas-fee 1000000ugnot \
  --gas-wanted 2000000 \
  --remote https://rpc.latest.testnets.gno.land:443 \
  --chainid test5 \
  tavernkeeper

# 2. Fund the house (at least 50 GNOT)
gnokey maketx call \
  --pkgpath "gno.land/r/<keeper-address>/tavern-dice" \
  --func FundHouse \
  --send 100000000ugnot \
  --gas-fee 1000000ugnot \
  --gas-wanted 2000000 \
  --remote https://rpc.latest.testnets.gno.land:443 \
  --chainid test5 \
  tavernkeeper

# 3. Check it live
gnokey query auth/accounts/<keeper-address> \
  --remote https://rpc.latest.testnets.gno.land:443
# Realm page: https://onyx.testnets.gno.land/r/<keeper-address>/tavern-dice
```

After deploy, update `web/config.js` with the real realm path and the
live realm URL in this README.

If `gnokey maketx` fails with a TLS error through the VM egress proxy,
the fallback is: sign the transaction offline
(`gnokey maketx ... --dry-run` → sign) and broadcast it with `curl`
to the testnet RPC.

## Hackathon submission checklist

- [x] Genuine Gno realm (stateful, on-chain logic + funds)
- [x] Public repo, README, MIT license
- [x] Local tests green (`gno test`, 9 tests)
- [ ] Deploy live on Gno.land testnet + link (needs faucet hCaptcha)
- [ ] Demo video (max 3 min) of the deployed game
- [ ] Submit on DoraHacks before **18 Dec 2026 08:00 WIB**

## License

MIT — see [LICENSE](LICENSE).
