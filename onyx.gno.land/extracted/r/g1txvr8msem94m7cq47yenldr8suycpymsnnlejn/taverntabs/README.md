# Tavern Tab

A shared tab, kept on chain.

Someone pays for the round, records it here with who it was for, and the realm
answers the only question a group actually asks: **who owes whom, and in how few
transfers can it be cleared.**

Built for the Gnome Tavern hackathon on Gno.land. Deployed on the Onyx testnet:

    gno.land/r/g1txvr8msem94m7cq47yenldr8suycpymsnnlejn/tavern

Browse it at
`https://latest.testnets.gno.land/r/g1txvr8msem94m7cq47yenldr8suycpymsnnlejn/tavern`

## Why this exists

Splitting a bill is a solved problem until someone has to hold the spreadsheet.
Then the spreadsheet is one person's, the numbers are unverifiable, and the
group argues about a total nobody can check. A tab that lives on chain is
readable by everyone in it, cannot be quietly edited by the person who paid, and
answers the settlement question with arithmetic instead of a group chat.

## What it does

- `NewTab(name, members)` opens a tab. The caller is always a member. Members are
  passed as a comma-separated list of `g1...` addresses.
- `AddExpense(tabID, amount, memo, forWhom)` records that the caller paid
  `amount` for `forWhom` (empty means the whole tab). Only members of a tab can
  add to it, and an expense cannot name someone outside it.
- `CloseTab(tabID)` freezes a tab. Only its owner can close it.
- `Render(path)` is what gnoweb shows: the tab index, and per tab the member
  list, the expense table, every balance, and the settlement list.
- Read-only helpers for clients: `Tabs()`, `TabAt(id)`, `Total(id)`,
  `Balances(id)`, `Transfers(id)`.

Amounts are `int64` minor units (cents). There are no floats anywhere in the
realm, so the arithmetic is exact and the tab is currency-agnostic: it does not
care whether the group is spending dollars, euros or rupiah.

## The maths

Two pure functions carry the product, and both are tested directly:

- `SplitEven(amount, n)` splits an amount into `n` parts that always sum back to
  the amount. The remainder goes to the first participants, one unit each, so
  `1000` across three people is `334, 333, 333` and never `333, 333, 333` with a
  cent lost.
- `NetBalances(expenses)` credits each payer the full amount and debits every
  participant their share. The result always sums to zero.
- `Settle(balances)` clears the tab with the fewest payments it can: largest
  debtor pays largest creditor, repeatedly. Transfers never exceed members minus
  one, and a square tab produces none.

Settlement is a suggestion computed from the ledger, not a payment. The realm
never moves tokens; it tells the group what to do.

## Who can do what

The caller's address comes from the realm itself (`cur.Previous()`), never from
an argument, so nobody can record an expense in someone else's name. Only a
tab's members can add expenses to it, and only its owner can close it. Both
rules have tests.

## Run the tests

```sh
# one-time: prebuilt binaries, plus the source tree the toolchain reads its stdlibs from
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh
git clone --depth 1 --branch v1.8.1 https://github.com/gnolang/gno ~/gno
export PATH="$PATH:$HOME/.gno/bin" GNOROOT="$HOME/gno"

gno fmt ./...
gno lint ./...
gno test -v ./...
```

Six tests cover the split arithmetic (including the remainder cases), the
zero-sum property of balances, that settlement clears every balance, that a
square tab produces no transfers, money formatting, and a full
`NewTab -> AddExpense -> Render` pass through the realm.

## Deploy it yourself

```sh
# a fresh key, then 100 GNOT from https://faucet.gno.land (pick Onyx)
gnokey add mykey
gnokey query bank/balances/<your-g1-addr> -remote https://rpc.onyx.testnets.gno.land:443

# the module path in gnomod.toml must match -pkgpath, and the last segment must
# match the package name in the .gno files
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-addr>/tavern" \
  -pkgdir . \
  -gas-fee 100000ugnot -gas-wanted 80000000 -max-deposit 5000000ugnot \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 \
  mykey
```

Two things cost me a failed transaction each, so they are worth writing down: the
fee must be at least `gas-wanted / 1000` ugnot, and a realm deploy needs far more
gas than a plain call (about 19.6M used here), so `-gas-wanted 80000000` with
`-simulate skip` is what worked. A deploy costs roughly 0.1 GNOT including the
storage deposit. A new package is enabled a few seconds after the transaction
lands; a call in the same breath can fail with an internal error.

## Notes on the toolchain

Gno is an interpreted Go, so the realm reads like Go with two differences that
matter: state lives in package-level variables that the chain persists after
each transaction, and the functions that change state are "crossing" functions
whose first parameter is the current realm.

The realm was developed against gno v1.8.1. `GNOROOT` must point at a source
checkout of the same tag, because the prebuilt `gno` binary reads the stdlib
sources from it.
