# BarTab — split bills on-chain

**BarTab** is a split-bill (*patungan*) escrow realm for [Gno.land](https://gno.land),
built for the [DoraHacks Gnome Tavern](https://dorahacks.io/hackathon/gnome-tavern/detail)
hackathon (realm **BarTab**).

Everyone has been there: one friend pays the restaurant, the rest promise to
transfer "later", and the money never quite arrives. BarTab moves the whole
flow on-chain. A group opens a tab, records shared expenses, and each member
pays their exact share in `ugnot` into the realm's escrow. Once everyone has
paid in full, the tab settles: the realm pays the whole escrow to the payer —
the person who fronted the money. No chasing, no spreadsheets, no trust
required beyond the code.

There was no split-bill realm on the Onyx testnet when this was built, and a
multi-party money flow is exactly the kind of thing that exercises the
banker properly — which is why BarTab is the Gnome Tavern entry.

## How it works

```
1. Alice creates a tab               CreateTab("Bukber")            -> tab #1
2. Alice adds Bob and Carol          AddMember(1, bob) / AddMember(1, carol)
3. Alice records the bill            AddExpense(1, "Nasi Padang", 900000, "equal", "")
4. Each member pays their share      PayShare(1)  --send 300000ugnot   (x3)
5. Anyone settles once all paid      Settle(1)
   -> realm sends 900000 ugnot to Alice (the payer)
```

The payer, when also a member, pays their own share like everyone else and
gets it back at settle time — so their net position is exactly "reimbursed
by the others". Accounting stays uniform: escrow always equals the sum of
all shares, which always equals the sum of all expenses.

## Functions

All amounts are `ugnot` (`int64` — Gno coin amounts are `int64`). Every
state-changing function requires a direct user call (`gnokey maketx call`).

| Function | Description |
|---|---|
| `CreateTab(name string) int` | Open a tab. The creator becomes the first member and the default payer. Returns the tab ID. |
| `AddMember(tabID int, addr address)` | Add a member. Caller must be the creator or a member. Not allowed after the first payment. A late joiner owes nothing for earlier expenses. |
| `SetPayer(tabID int, payer address)` | Change who receives the escrow at settle time. Only the creator, only before the first payment. |
| `AddExpense(tabID int, desc string, amount int64, splitMode string, shares string)` | Record a bill. Only members. `splitMode` is `"equal"` or `"custom"`; `shares` is a comma-separated list like `"50,30,20"` for custom splits, `""` for equal. |
| `PayShare(tabID int)` | Pay the caller's remaining share, attached with `--send`. The amount must equal the remaining share **exactly** — under- and overpayment are rejected. |
| `Settle(tabID int)` | Pay the whole escrow to the payer. Only when every member has paid in full. Caller must be a member or the payer. After settling, the tab is immutable. |
| `TabStatus(tabID int) string` | `"Open"` or `"Settled"`. |
| `MyShare(tabID int) (owed, paid int64)` | The caller's owed and paid amounts for the tab. |
| `RealmBalance() int64` | The realm's live `ugnot` balance. |
| `Render(path string) string` | Markdown view. `Render("")` lists all tabs; `Render("<id>")` shows one tab: members, who paid, totals, expenses. |

### Custom splits

`shares` accepts two forms (validated in the realm):

- **Percentages** — shares summing to `100`, e.g. `"50,30,20"` on a 1000
  ugnot bill gives 500 / 300 / 200. Rounding remainders go to the earliest
  members.
- **Absolute ugnot** — shares summing to the expense amount, e.g.
  `"400,350,250"` on a 1000 ugnot bill.

Anything else (wrong length, negative, wrong sum, malformed) panics.

Equal splits divide evenly in whole ugnot; the division remainder goes one
ugnot at a time to the earliest members, so shares always sum to the bill
exactly.

## Design decisions

- **Exact payments only.** `PayShare` rejects under- and overpayment, so
  no leftover can arise through the public API. `Settle` still forwards
  the *entire* escrow to the payer (rather than a computed total), so even
  coins sent to the realm address by mistake can never get stuck.
- **No new members after money moves.** Adding a member after the first
  payment would leave their share of past expenses ambiguous, so it is
  rejected. Members added before any payment owe nothing for earlier
  expenses.
- **Payer is changeable, but only early.** `SetPayer` lets the creator
  point the payout at whoever actually fronted the money — but only before
  the first payment locks the arrangement in.
- **Settled tabs are immutable.** No new members, expenses, payments, or
  re-settlement.
- **Shares are a string, not `[]int64`.** `gnokey maketx call` cannot
  encode integer slices (its arg converter only supports byte slices), so
  a comma-separated string keeps the CLI — the primary way to call the
  realm — working. Found during live devnet testing.
- **Limits:** max 32 members and 64 expenses per tab, tab name ≤ 64 chars,
  expense description ≤ 128 chars, to keep per-tab loops bounded.

## Security

- Every state-changing function requires a direct EOA call:
  `runtime.AssertOriginCall()` + `cur.Previous().IsUserCall()`. Calls
  relayed through another realm or a `maketx run` script are rejected.
- Payments are verified with `unsafe.OriginSend()` paired with the
  `IsUserCall()` guard — the pairing the Gno security guide requires,
  so the attached coins are guaranteed to have landed at this realm.
- Payouts use a `BankerTypeRealmSend` banker, which can only spend this
  realm's own address. Balances are read with a readonly banker's
  single-denom `GetCoin`, never `GetCoins().AmountOf`.
- Validation failures panic, following Gno convention.
- `Render` sanitizes user-supplied names and descriptions so they cannot
  break the Markdown table or inject links/formatting.

Code shape note: each mutating function is a thin guarded wrapper around
an unexported inner function holding the validation and state logic.
`AssertOriginCall()` and `cur.Previous()` are both frame-sensitive, so
both must stay inline in the entrypoint; the inner functions take explicit
inputs (caller address, attached coins) so they can be unit-tested
directly. See `bartab.gno` header comment for the full reasoning.

## Testing

Requires Gno v1.8.1 (`gno`, `gnokey`, `gnodev` on `PATH`,
`GNOROOT` pointing at the Gno source tree).

```sh
export PATH="$HOME/.gno/bin:$PATH" GNOROOT="$HOME/.gno/src"
gno fmt ./...    # clean
gno lint ./...   # 0 issues
gno test ./...   # 17 tests, all passing
```

The suite (`bartab_test.gno`) covers: tab creation and validation, member
rules, equal splits (including remainder handling), custom splits
(percent, absolute, rounding, and every invalid form), exact payment,
under/over/foreign-denom/non-member payment rejection, double-payment
rejection, relay rejection through another realm, premature settlement,
payout balances (payer-as-member refund and payer-by-`SetPayer`),
member-add and payer-change locks after payments start, late-joiner
semantics, immutability after settle, excess-escrow forwarding, `Render`
output, and `MyShare` access control.

Tests use only the standard library (no `gno.land/p/...` test helpers —
the sandbox cannot reach the chain to download them): addresses from
`chain.PackageAddress`, caller simulation with
`testing.SetRealm(testing.NewUserRealm(...))`, payments with
`testing.SetOriginSend`, realm funding with `testing.IssueCoins`, and
panics caught with `revive()` (cross-realm) or `defer`+`recover`
(same-realm).

### End-to-end on a local devnet (verified 2026-12-11)

The full flow was also exercised with real transactions on `gnodev local`
(chain-id `dev`, realm `gno.land/r/demo/bartab`): three funded dev keys,
`CreateTab` → `AddMember` × 2 → `AddExpense` (900000 ugnot, equal) →
`PayShare --send 300000ugnot` × 3 → `Settle`. After settling,
`TabStatus(1)` returned `"Settled"`, `RealmBalance()` returned `0`, and
`Render("1")` showed all three members `300000 / 300000 / paid in full`
with `Escrow paid out: 900000 ugnot` to the payer.

## Deploy to Onyx testnet

> Human steps (faucet needs an hCaptcha). Do not deploy from this repo
> without the deployer's funded key.

1. **Get testnet funds:** https://faucet.gno.land (hCaptcha, human step).
2. **Create a key:** `gnokey add <name>` (keep the mnemonic private).
3. **Point the module at your address** — in `gnomod.toml` and the
   `pkgPath` const in `bartab.gno`, replace `gno.land/r/demo/bartab` with
   `gno.land/r/<your-g1-address>/bartab`.
4. **Check and deploy:**
   ```sh
   gno lint ./... && gno test ./...
   gnokey maketx addpkg <name> --remote https://rpc.testnets.gno.land \
     --chainid onyx --gas-fee 10000000ugnot --gas-wanted 20000000 \
     --pkgpath gno.land/r/<your-g1-address>/bartab --pkgdir .
   ```
5. **Verify:** open
   `https://onyx.testnets.gno.land/r/<your-g1-address>/bartab` and run the
   demo flow below.

## Demo plan (video, ~2 minutes)

1. Three friends, one dinner bill. Alice creates tab "Bukber" on-chain.
2. Alice adds Bob and Carol; adds the 900000 ugnot bill, split equal.
3. Bob pays 300000, Carol pays 300000 — Render shows who still owes.
4. Alice pays her 300000. Status flips; Alice settles.
5. Close on Render: all `paid in full`, `Escrow paid out: 900000 ugnot`,
   realm balance `0`. The punchline: nobody had to chase anyone.

## Project layout

```
bartab.gno       realm (guarded entrypoints + logic + Render)
bartab_test.gno  17 unit tests (stdlib only)
gnomod.toml      module gno.land/r/demo/bartab (placeholder for deploy)
README.md        this file
LICENSE          MIT
```

## License

MIT — see [LICENSE](LICENSE).
