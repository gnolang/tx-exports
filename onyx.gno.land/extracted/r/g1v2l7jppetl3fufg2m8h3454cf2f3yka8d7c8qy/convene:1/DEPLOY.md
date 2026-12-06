# Convene — Onyx testnet deploy runbook

Chain: Onyx (`onyx-1`) · RPC `https://rpc.onyx.testnets.gno.land:443` ·
Explorer/gnoweb `https://onyx.testnets.gno.land` · Faucet https://faucet.gno.land

All funds are testnet GNOT from the faucet. Nothing here touches real money.

## 0. Toolchain

```sh
export PATH="$HOME/.gno/bin:$PATH"
git clone --depth 1 --branch v1.8.0 https://github.com/gnolang/gno.git ~/gno-src
export GNOROOT="$HOME/gno-src"
cd convene && gno lint ./... && gno test ./...   # must be green before deploying
```

## 1. Create the deploy key (testnet only)

```sh
gnokey add convene-deployer   # SAVE the mnemonic; this key controls the realm path
gnokey list                   # note the g1... address = <DEPLOYER>
```

## 2. Fund it

Open https://faucet.gno.land, request Onyx test GNOT for `<DEPLOYER>`
(field reports ~100 GNOT per claim; deployment deposit + gas is far below that).

```sh
gnokey query bank/balances/<DEPLOYER> -remote https://rpc.onyx.testnets.gno.land:443
```

## 3. Point the module at the deployer address

In `gnomod.toml`, replace the placeholder module with:

```
module = "gno.land/r/<DEPLOYER>/convene"
gno = "0.9"
```

Re-run `gno test ./...` after the rename.

## 4. Publish the realm

```sh
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<DEPLOYER>/convene" \
  -pkgdir . \
  -deposit 100000000ugnot \
  -gas-fee 1000000ugnot -gas-wanted 2000000 \
  -broadcast -chainid onyx-1 \
  -remote https://rpc.onyx.testnets.gno.land:443 convene-deployer
```

Verify in the explorer: `https://onyx.testnets.gno.land/r/<DEPLOYER>/convene`
(the Render board should show "No events yet").

## 5. Seed the demo flow (also the demo-video script)

Create a second key `convene-guest`, fund it from the faucet, then:

```sh
RPC=https://rpc.onyx.testnets.gno.land:443
PKG=gno.land/r/<DEPLOYER>/convene
START=$(( $(date +%s) + 7*24*3600 ))   # one week ahead

# organizer creates a 2-seat event
gnokey maketx call -pkgpath $PKG -func CreateEvent \
  -args "Convene Demo Night" -args $START -args 2 \
  -gas-fee 1000000ugnot -gas-wanted 2000000 -broadcast -chainid onyx-1 -remote $RPC convene-deployer

# guest RSVPs -> confirmed; deployer-page now lists the event
gnokey maketx call -pkgpath $PKG -func RSVP -args 0 \
  -gas-fee 1000000ugnot -gas-wanted 2000000 -broadcast -chainid onyx-1 -remote $RPC convene-guest

# read-only checks (no key needed)
gnokey query vm/qeval -remote $RPC -data "$PKG.Render(\"\")"
gnokey query vm/qeval -remote $RPC -data "$PKG.Render(\"0\")"
```

For the waitlist-promotion scene, add two more funded guest keys: fill the
event to capacity, have the third guest RSVP (waitlisted:1), then have the
first guest `CancelRSVP` and show the promotion on the event page.

## 6. Record for DoraHacks

- Deployment link: `https://onyx.testnets.gno.land/r/<DEPLOYER>/convene`
- Demo video: follow the storyboard in SUBMISSION.md (90 seconds).
- Submit on https://dorahacks.io/hackathon/gnome-tavern/detail before
  **2026-12-18 01:00 UTC** with: repo link, deployment link, demo video,
  short description (draft in SUBMISSION.md).
