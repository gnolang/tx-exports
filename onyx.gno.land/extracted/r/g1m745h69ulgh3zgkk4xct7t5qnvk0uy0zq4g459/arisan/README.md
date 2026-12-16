# Arisan — rotating savings circles on Gno.land

Arisan is the rotating savings tradition practiced all over Indonesia: a
fixed group contributes the same amount every round, and each round the
whole pot goes to one member, in turn, until everyone has received it
once. Offline it runs on trust in whoever holds the money — and that
person sometimes disappears with it. This realm holds the money instead.

Built for the **Gnome Tavern Hackathon** (DoraHacks). Target network:
Gno.land testnet **Onyx** (`onyx-1`).

## How it works

1. **Create** — `CreateCircle(name, contribution, size, roundDays)`.
   Contribution is in `ugnot` (1 GNOT = 1,000,000 ugnot), group size
   3–12, each round gets 1–90 days. The creator is member #1.
2. **Join** — `JoinCircle(id)` until the circle is full. **Join order is
   payout order**, fixed and public from the start: no draw, no keeper
   discretion, nobody can reorder who gets paid when.
3. **Start** — creator calls `StartCircle(id)` once full.
4. **Contribute** — every round, each member sends exactly the agreed
   contribution with a real coin send (`-send <amount>ugnot`). The moment
   the last contribution lands, the pot (`contribution × members`) pays
   out to that round's recipient **in the same transaction**.
5. **Default protection** — if a round misses its deadline, anyone can
   call `CancelStalled(id)`: every contribution of the unfinished round
   is refunded to its sender. Completed rounds are untouched and nobody's
   money stays locked in a dead circle.

Members can also `LeaveCircle(id)` before start, and the creator can
`CancelCircle(id)` before start (no coins are held yet, nothing to refund).

The realm takes no fee. It can never pay out more than it received for
the current round: contributions are exact-amount checked, one per member
per round, and only direct user calls are accepted for payment
(`cur.Previous().IsUserCall()`), so an intermediate realm cannot fake a
contribution with a phantom `OriginSend`.

## Run the tests

Requires the Gno toolchain (developed against **gno v1.8.1**):

```bash
# install: https://docs.gno.land/builders/getting-started/
gno fmt ./...
gno lint ./...
gno test -v .
```

The test suite covers the full 3-member / 3-round lifecycle with real
balance assertions (each recipient ends with exactly the 3000ugnot pot),
exact-amount / non-member / double-contribution guards, leave + cancel
before start, and the stalled-round refund path.

## Deploy to Onyx testnet

```bash
export PATH="$PATH:$HOME/.gno/bin"
gnokey add arisan-dev            # note the g1... address
# fund it: https://faucet.gno.land  (pick the Onyx testnet)
gnokey query bank/balances/<g1-address> -remote https://rpc.onyx.testnets.gno.land:443

# point the module at your own address namespace, then deploy:
#   gnomod.toml: module = "gno.land/r/<g1-address>/arisan"
gnokey maketx addpkg \
  -pkgpath gno.land/r/<g1-address>/arisan \
  -pkgdir . \
  -gas-fee 100000ugnot -gas-wanted 100000000 \
  -broadcast -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 \
  arisan-dev
```

Live realm: _pending deployment — link added at submission time._

## Try it (gnokey)

```bash
PKG=gno.land/r/<g1-address>/arisan
RPC=https://rpc.onyx.testnets.gno.land:443
COMMON="-gas-fee 20000ugnot -gas-wanted 20000000 -broadcast -chainid onyx-1 -remote $RPC"

# alice opens a 3-person circle, 0.1 GNOT each per round, 7 days per round
gnokey maketx call -pkgpath $PKG -func CreateCircle \
  -args "Tavern Regulars" -args 100000 -args 3 -args 7 $COMMON alice
# bob and citra join circle 1
gnokey maketx call -pkgpath $PKG -func JoinCircle -args 1 $COMMON bob
gnokey maketx call -pkgpath $PKG -func JoinCircle -args 1 $COMMON citra
# alice starts it
gnokey maketx call -pkgpath $PKG -func StartCircle -args 1 $COMMON alice
# everyone contributes round 1 — the third call pays alice the 0.3 GNOT pot
gnokey maketx call -pkgpath $PKG -func Contribute -args 1 -send 100000ugnot $COMMON alice
gnokey maketx call -pkgpath $PKG -func Contribute -args 1 -send 100000ugnot $COMMON bob
gnokey maketx call -pkgpath $PKG -func Contribute -args 1 -send 100000ugnot $COMMON citra
```

Or open the realm page on gnoweb — `Render` lists every circle and each
circle's page shows members, who has contributed this round, who already
received the pot, and the round deadline.

## Design notes & limits

- **Payout order = join order.** Deliberate: fully transparent, no
  randomness to game. Groups that want a draw can agree the order
  off-chain and join in that order.
- **A default cancels the circle**, it doesn't slash anyone — there is
  no collateral in v1. Members who already received a pot in earlier
  rounds keep it; that social-trust residue is inherent to arisan and is
  stated plainly rather than hidden.
- Exact-amount contributions only; overpaying is rejected instead of
  silently kept.
- Circle names are charset-validated (letters, digits, space, `-`, `_`)
  so `Render` output can't be injected with markdown.

## License

MIT
