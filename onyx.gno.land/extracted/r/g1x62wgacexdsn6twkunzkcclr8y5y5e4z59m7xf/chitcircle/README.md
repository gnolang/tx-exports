# ChitCircle — rotating savings circles on Gno.land

A chit fund (ROSCA) without an organiser. A group of friends each
contributes a fixed amount every round; the whole pot is paid
automatically to one member per round, in join order. After as many
rounds as there are members, everyone has received the pot once.

Built for the **Gnome Tavern Hackathon** (DoraHacks, $40,000 prize pool
in GNOT, submissions close 2026-12-18 01:00 UTC).

## How it works

1. `CreateCircle(name, contribution, maxMembers, roundDays)` — the
   creator is member #1 and receives the first pot.
2. `JoinCircle(id)` — friends join; the circle auto-starts when full,
   or the creator calls `StartCircle(id)` early with 3+ members.
3. `Contribute(id)` with exactly `contribution` ugnot attached
   (`-send`). When the last member pays, the pot is sent to that
   round's member in the same transaction.
4. `ExpireRound(id)` — if a round misses its deadline, anyone can
   close the circle and every contribution of that round is refunded.
   A member who stops paying can never lock the others' funds.
5. `CancelCircle(id)` — the creator can cancel before the start; no
   funds are held before the start.

## Safety

- Contributions are accepted only from a direct user call
  (`maketx call`) with exactly the fixed amount, so the
  `OriginSend` receipt check cannot be spoofed by an intermediary
  realm or a `maketx run` script.
- One contribution per member per round; non-members cannot pay in.
- Circle names are charset-restricted, so `Render` output is safe.
- No admin, no organiser custody: the realm only ever holds the
  current round's contributions, and only until the pot is paid or
  refunded.

## Run it locally

```bash
export PATH="$HOME/workspace/tools/gno/bin:$PATH"
export GNOROOT="$HOME/workspace/tools/gno/src"
gno test -v .     # 6 tests
gno lint .
gnodev local .    # http://127.0.0.1:8888/r/g1x62wgacexdsn6twkunzkcclr8y5y5e4z59m7xf/chitcircle
```

## Deploy to Onyx testnet

Needs testnet GNOT from the faucet (https://faucet.gno.land/, hCaptcha)
for address `g1x62wgacexdsn6twkunzkcclr8y5y5e4z59m7xf`, then:

```bash
./deploy.sh
# live at https://onyx.testnets.gno.land/r/g1x62wgacexdsn6twkunzkcclr8y5y5e4z59m7xf/chitcircle
```

## Example calls

```bash
# Create a 3-member circle, 100000ugnot (0.1 GNOT) per round, 7-day rounds
gnokey maketx call -pkgpath gno.land/r/g1x62wgacexdsn6twkunzkcclr8y5y5e4z59m7xf/chitcircle \
  -func CreateCircle -args "Family Circle" -args 100000 -args 3 -args 7 \
  -gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 manoj8875

# Contribute to circle 1
gnokey maketx call -pkgpath gno.land/r/g1x62wgacexdsn6twkunzkcclr8y5y5e4z59m7xf/chitcircle \
  -func Contribute -args 1 -send 100000ugnot \
  -gas-fee 1000000ugnot -gas-wanted 20000000 -broadcast \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 manoj8875
```

## Tests

6 tests cover the full 3-round happy path (every member receives the
pot), creation validation, join/start/cancel rules, contribution
rules (wrong amount, non-member, double payment), deadline expiry
with refunds, early start, and `Render` output.
