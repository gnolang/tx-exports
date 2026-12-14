# Lingkar — rotating savings circles (arisan) on Gno.land, no treasurer

**Gnome Tavern Hackathon entry (DoraHacks / Gno.land) · Onyx testnet (`onyx-1`)**

In Indonesia and across Southeast Asia, millions of people save through
*arisan*: a circle of friends, family, or coworkers each contribute the same
amount every round, and one member takes the whole pot each round, rotating
until everyone has received once. It is one of the oldest savings technologies
in the world — and its weak point is trust. One person (the treasurer) holds
everyone's money, and a member who already received an early pot can simply
stop paying.

**Lingkar removes both failure modes.** The realm escrows every coin; there is
no treasurer, no owner, no admin key, and no fee. The deployer has exactly the
same powers as any other address: none.

## The two rules that make it work

1. **Bond = one contribution.** Every member posts a bond equal to one round's
   contribution when joining, escrowed by the realm.
2. **Miss a round, your bond pays.** If a member doesn't contribute before the
   deadline, the realm covers their share from their bond, so the round's
   recipient always receives the full pot. A member whose bond is empty
   **cannot collect their own pot** until they replenish the bond — the pot
   waits in escrow, publicly, until they do.

Rule 2 is the key: an early recipient's future contributions are already
collateralised, so taking the pot and disappearing costs exactly what running
would save. The classic arisan default is priced out by construction.

A public cross-circle **reputation** record (completed / on-time / late /
defaults) follows every address, so a good payer in one circle is visibly a
good payer in the next.

## How a circle runs

```
CreateCircle(name, contribution, maxMembers, roundSecs)  + bond (-send)
Join(circleId)                                            + bond (-send)
Start(circleId)                    creator, ≥3 members; rotation = join order
Contribute(circleId)               each member, each round (-send exact)
SettleRound(circleId)              anyone, once all paid or deadline passed
ReplenishBond(circleId)            after a miss; releases any held pot
Leave / CancelCircle               before Start only; bonds refund in full
```

After the final round the circle completes and all remaining bonds return
automatically. `EscrowOf(id)` exposes exactly what the realm should hold for a
circle (bonds + held pots + current-round contributions), so anyone can audit
solvency against `RealmBalance()`.

## Try it

- **Live realm (Onyx testnet):** https://onyx.testnets.gno.land/r/g1dp0c4s4q9x6faxtj0rhwkj7jlfnqwy2zpar6l0/lingkar
  *(deployment pending faucet funding — see Status below)*
- **Realm path:** `gno.land/r/g1dp0c4s4q9x6faxtj0rhwkj7jlfnqwy2zpar6l0/lingkar`
- Read the board in gnoweb, or call it:

```bash
# Create a 5-member circle, 1 GNOT per weekly round (bond = 1 GNOT)
gnokey maketx call \
  -pkgpath "gno.land/r/g1dp0c4s4q9x6faxtj0rhwkj7jlfnqwy2zpar6l0/lingkar" \
  -func CreateCircle -args "Warung Maju" -args 1000000 -args 5 -args 604800 \
  -send 1000000ugnot -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  -broadcast <your-key>
```

## Run the tests

Requires the Gno toolchain (developed against **v1.8.1**):

```bash
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh
export PATH="$HOME/.gno/bin:$PATH"
# The prebuilt binaries ship a compiled-in GNOROOT that may not exist on your
# machine; point GNOROOT at a checkout of the matching tag if `gno test` fails:
#   git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno
#   export GNOROOT="$PWD/gno"
cd realm/lingkar
gno fmt -w ./... && gno lint ./... && gno test -v .
```

Results (14 Dec 2026, Gno v1.8.1): **6/6 tests pass, lint clean** — full
3-round cycle, miss-covered-by-bond + held pot + replenish release, default
with empty bond, 13 guard cases, leave/cancel refunds, Render. A local
`gnodev` end-to-end run (deploy → `CreateCircle` → gnoweb render) is scripted
in `scripts/demo-local.sh`.

## Deploy to Onyx

```bash
scripts/deploy-onyx.sh   # simulate first, then broadcast; see script header
```

The faucet (https://faucet.gno.land, pick **Onyx**) is captcha-gated, so the
funding step is done by a human; everything else is scripted. A realm cannot
be redeployed at the same path, so deploy only after `gno test` is green.

## Security notes

- Coin-moving functions accept **direct user calls only**
  (`cur.Previous().IsUserCall()`), paired with reading the amount from
  `unsafe.OriginSend()` — the canonical Gno pattern. An intermediate realm or
  `maketx run` ephemeral realm cannot fake a payment.
- Exact-amount sends only; other denoms refused; non-payable functions refuse
  coins so nothing can get stranded in escrow.
- State is updated before any payout (checks-effects-interactions).
- No owner/admin/pause/withdraw function exists. Nobody — including the
  deployer — can move escrowed funds outside the circle rules.

## Status

- ✅ Realm complete, 6/6 tests, lint clean, local gnodev e2e verified (14 Dec 2026)
- ⏳ Onyx deployment: waiting on faucet funding for the deployer address
  `g1dp0c4s4q9x6faxtj0rhwkj7jlfnqwy2zpar6l0` (captcha step), then
  `scripts/deploy-onyx.sh` + seed demo circle
- 🎥 Demo video: `demo/lingkar-demo.mp4` in this repo

## Roadmap (retention phase)

Mainnet deployment, Adena-friendly join flow, randomised rotation option
(commit-reveal), GRC20 contributions, circle templates for warung/koperasi
groups, and a reputation-gated "trusted circles" directory.

## Disclosure

Built with AI assistance (Muse) under the direction of Edi Sulistiyanto
(GitHub @Eday25), Purworejo, Indonesia. Testnet only; no real funds.
