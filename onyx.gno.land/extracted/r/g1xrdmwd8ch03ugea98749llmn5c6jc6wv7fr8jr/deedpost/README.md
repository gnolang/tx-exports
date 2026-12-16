# Deedpost

A public registry of agent deeds on Gno.land: who may act for whom, in
what scope, up to what declared cap, and until when. Verify before you
trust an agent.

Built for the Gnome Tavern Hackathon (DoraHacks). Independent entry, not
affiliated with Gno.land or DoraHacks.

## Why

AI agents increasingly act for people: scouting mints, watching prices,
drafting reports. Today anyone can claim "I act for X" and there is no
public, checkable record. Deedpost is that record. An owner posts a
deed naming a delegate, the delegate acknowledges it, and anyone can
verify the claim on-chain in one call. The owner can revoke at any
time; the delegate can renounce.

Deedpost is inert by design: it never holds, moves, or approves coins.
The cap is a declared allowance ceiling other software can check, not
custody. Wallets keep enforcing real spending rules; Deedpost supplies
the public signal.

## Realm

- Path: `gno.land/r/g1xrdmwd8ch03ugea98749llmn5c6jc6wv7fr8jr/deedpost`
- Deployer: `g1xrdmwd8ch03ugea98749llmn5c6jc6wv7fr8jr`
- Testnet (Onyx, `onyx-1`): https://onyx.testnets.gno.land/r/g1xrdmwd8ch03ugea98749llmn5c6jc6wv7fr8jr/deedpost (pending faucet funding, see Status)
- Mainnet (`gnoland-1`): same path, pending GNOT for deploy (see Status)

## How it works

| Function | Who | What |
| --- | --- | --- |
| `PostDeed(delegate, title, scope, capUgnot, expiryHeight)` | owner | Register a deed, returns its id |
| `Acknowledge(id)` | delegate | Accept the deed; only then does it verify |
| `Revoke(id)` | owner | Close the deed at any time |
| `Renounce(id)` | delegate | Walk away from the deed |
| `Verify(id, delegate)` | anyone | True only if acknowledged, active, unexpired |
| `IsActive(id)`, `DeedCount()` | anyone | Registry state |
| `Render("")`, `Render("deed/<id>")` | anyone | Human-readable registry in gnoweb |

Caller identity comes from `cur.Previous().Address()` with a live-realm
guard (`cur.IsCurrent()`), never from transaction origin, so an
intermediary realm cannot pass itself off as the owner or delegate.
Caller-controlled text is markdown-escaped in `Render`.

## Run the tests

Requires the Gno toolchain (built and tested with Gno v1.9.0; Onyx runs
v1.9.0-rc.2, mainnet v1.9.0) and a Gno source tree for `GNOROOT`:

```sh
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh
export PATH="$HOME/.gno/bin:$PATH"
git clone --depth 1 --branch v1.9.0 --filter=blob:none --sparse https://github.com/gnolang/gno.git gnoroot
git -C gnoroot sparse-checkout set gnovm/stdlibs examples
export GNOROOT="$PWD/gnoroot"
cd deedpost
gno fmt -w .
gno lint ./...
gno test -v .
```

Result on 15 Dec 2026: `gno lint` clean, 4/4 tests pass
(post/acknowledge/verify/revoke, renounce, validation, render escaping).

## Deploy

Fund the deployer from the faucet first (testnet:
https://faucet.gno.land, pick Onyx; one request is enough), then:

```sh
gnokey maketx addpkg \
  -pkgpath "gno.land/r/g1xrdmwd8ch03ugea98749llmn5c6jc6wv7fr8jr/deedpost" \
  -pkgdir deedpost \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  deedpost
```

Storage deposit is 100 ugnot per byte; the package is about 10 KB, so
expect roughly 1 GNOT locked as deposit plus gas. Use
`-simulate only` first to size gas. Mainnet is the same command with
`-chainid gnoland-1 -remote https://rpc.gno.land:443` and real GNOT.
Check package approval status at https://gpas.onyx.testnets.gno.land
(testnet) after deploying; a new package enables a few seconds after
`addpkg`.

## Status

Honest status as of 15 Dec 2026 21:20 UTC: code complete, tests green,
deploy simulated against Onyx RPC and rejected only because the
deployer account does not exist yet (unfunded). Testnet deploy waits on
the faucet hCaptcha step; mainnet deploy waits on GNOT (hackathon
batch or own funds). Links above go live once those steps land.

## Roadmap

- v1.1: deed lookup by delegate, expiry reminders in Render
- v1.2: importable verification helper package for other realms
- Retention phase: mainnet live, monthly releases, grow unique
  owners/delegates, get imported by another project

## Contact

Telegram @Sailer85, Discord mocatob, email mocatobaco@gmail.com
