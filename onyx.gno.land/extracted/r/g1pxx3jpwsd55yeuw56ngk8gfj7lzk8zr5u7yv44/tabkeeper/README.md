# Tabkeeper

A group expense ledger that lives entirely in one Gno realm — built for the
**Gnome Tavern Hackathon** (DoraHacks × Gno.land, submissions close
18 Dec 2026 01:00 UTC).

Open a tab, record who paid for what, and the realm keeps everyone's net
balance and computes the fewest settlement payments that zero the tab out.

**Live testnet deployment:** _pending faucet funding — link goes here after
deploy (see [Deploy](#deploy-onyx-testnet))._

## Why

Splitting group expenses usually means trusting one person's spreadsheet or
a closed app's database. Tabkeeper puts the ledger in a realm: every
expense, balance and settlement is shared, ordered, and impossible to edit
after the fact — and the Render page shows the whole tab to anyone with the
link, no wallet needed to read it.

Tabkeeper is deliberately **accounting only**. It never custodies coins, so
there is nothing to drain and no approval to grant. Members pay each other
however they like (bank transfer, GNOT, cash) and record the settlement;
the realm guarantees the numbers, not the payment rail.

## How it works

1. `CreateTab(name, creatorName, unit)` — open a tab. Amounts are integer
   minor units of `unit` (e.g. `USD cents`, `ugnot`), so splits are exact.
2. `JoinTab(tabID, displayName)` — join, or the creator adds you with
   `AddMember(tabID, address, displayName)`.
3. `AddExpense(tabID, title, amount, splitWith)` — record what you paid.
   `splitWith` is a comma-separated list of member addresses, or empty to
   split among everyone. Uneven remainders go to the first members in the
   list, one minor unit each — deterministic, visible in the code.
4. `SettlementPlan(tabID)` — the fewest payments that zero the tab
   (greedy netting: biggest debtor pays biggest creditor).
5. `RecordSettlement(tabID, to, amount)` — record a payment made outside
   the realm. Overpayment is rejected, so balances always settle to
   exactly zero.
6. `CloseTab(tabID)` — creator only, once every balance is zero. A tab can
   never be closed with debts still on it.

Read-only views: `TabCount()`, `BalanceOf(tabID, address)`,
`IsSettled(tabID)`, `SettlementPlan(tabID)`, `Version()`, and the Render
pages (`""` = all tabs, `tab/<id>` = one tab, `help`).

Guards: members-only expenses, no double-join, creator-only member-add and
close, amount caps, member/expense caps, duplicate/non-member split
rejection, no self-settlement, no overpayment.

## Run the tests

Requires the Gno toolchain v1.8.1 and a matching source tree for the
stdlib (`GNOROOT`), because the prebuilt `gno` binary looks up stdlibs
under `$GNOROOT/gnovm/stdlibs`:

```bash
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh \
  | sh -s -- --version v1.8.1
curl -fsSL -o /tmp/gno-v1.8.1.tar.gz \
  https://github.com/gnolang/gno/archive/refs/tags/v1.8.1.tar.gz
tar xzf /tmp/gno-v1.8.1.tar.gz -C /tmp
export GNOROOT=/tmp/gno-1.8.1
export PATH="$HOME/.gno/bin:$PATH"

cd tabkeeper
gno fmt ./...
gno lint ./...   # clean
gno test -v ./... # 4/4 pass
```

Tests cover the full flow to zero (expenses → plan → settlements → close),
deterministic uneven-split remainders, all guards, and the Render pages.

## Try it locally (gnodev)

```bash
gnokey add alice        # disposable dev key
gnokey add bob
gnodev .                # local chain + gnoweb on http://localhost:8888
# open http://localhost:8888/r/dev/tabkeeper
```

Local keys are auto-funded on gnodev. Then, from another terminal:

```bash
PKG=gno.land/r/dev/tabkeeper
gnokey maketx call -pkgpath $PKG -func CreateTab \
  -args "Weekend trip" -args "Alice" -args "USD cents" \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid dev -remote http://127.0.0.1:26657 alice
gnokey maketx call -pkgpath $PKG -func JoinTab \
  -args 1 -args "Bob" \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid dev -remote http://127.0.0.1:26657 bob
gnokey maketx call -pkgpath $PKG -func AddExpense \
  -args 1 -args "Dinner" -args 9000 -args "" \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid dev -remote http://127.0.0.1:26657 alice
gnokey query vm/qeval -remote http://127.0.0.1:26657 \
  -data "$PKG.SettlementPlan(1)"
# -> "g1<bob> -> g1<alice> : 4500"
```

## Deploy (Onyx testnet)

Packages are immutable and live under your address namespace, so set the
module path to your deployer address first, get test GNOT from the faucet
(hCaptcha, human step), simulate, then deploy:

```bash
# 1. https://faucet.gno.land — pick Onyx, paste your g1... address
# 2. point the module at your namespace
sed -i 's|gno.land/r/dev/tabkeeper|gno.land/r/<your-g1-address>/tabkeeper|' gnomod.toml
# 3. simulate to size gas + storage deposit, then deploy
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/tabkeeper" -pkgdir . \
  -simulate only \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/tabkeeper" -pkgdir . \
  -broadcast \
  -gas-fee 10000ugnot -gas-wanted 10000000 \
  -max-deposit 3000000ugnot \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>
# 4. view at https://onyx.testnets.gno.land/r/<your-g1-address>/tabkeeper
```

Storage deposit is 100 ugnot/byte; this realm's code is ~16.6 KB, so expect
roughly 1.7 GNOT of deposit plus gas — confirm with `-simulate only` and
adjust `-max-deposit` before broadcasting.

## Layout

- `tabkeeper.gno` — the realm: tabs, members, expenses, netting, guards
- `render.gno` — gnoweb pages (home, tab detail, help)
- `tabkeeper_test.gno` — 4 tests, full flow + guards + render

## License

MIT
