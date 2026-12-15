# SplitTab

**A shared expense tab for groups, built as a Gno.land realm — record who paid, split it equally, and see exactly who should pay whom.**

Roommates, trip buddies, and team-lunch crews all end up in the same group-chat argument: who paid for what, and who owes whom now? SplitTab puts that tab on-chain where every member can check it. A creator opens a tab, members join with a nickname, anyone records an expense they paid for the group, and the public board shows every expense, every balance, and a settlement plan — the shortest greedy list of "X pays Y" lines that zeroes everyone out.

> **Record-keeping only.** SplitTab never holds, moves, or escrows coins or money. The currency (USD, CNY, …) is just a label with no exchange rate and no payment rail. People settle outside the realm — cash, bank transfer, any coin — and the creditor confirms receipt on-chain. Because only the creditor can confirm, a debtor cannot mark themselves paid.

## How it works

1. The creator calls `CreateTab(title, currency, nickname, maxMembers)` and gets a tab ID. The creator is automatically the first member.
2. Each friend calls `JoinTab(tabID, nickname)` from their own address. Nicknames are unique within a tab so the settlement plan is never ambiguous.
3. Whoever paid for the group calls `AddExpense(tabID, description, amountCents)`. Amounts are integer cents (hundredths of the currency label): USD 90.00 is `9000`.
4. The board (`Render`) shows members, balances, expenses, confirmed settlements, and the settlement plan. `Render("1")` shows only tab 1.
5. The creator calls `CloseTab(tabID)` to freeze the bill — no new members or expenses, irreversibly. Settlements can still be confirmed after closing.
6. After paying a creditor outside the realm, the creditor calls `ConfirmReceipt(tabID, fromAddress, amountCents)`. Partial confirmations are allowed; confirming more than the outstanding balance is rejected.

Read helpers: `TabCount()`, `MemberCount(tabID)`, `ExpenseCount(tabID)`, `IsClosed(tabID)`, `IsMember(tabID, addr)`, `BalanceOf(tabID, addr)` (net cents: positive = is owed, negative = owes), `TotalSpent(tabID)`, `SettlementCount(tabID)`, `IsSettled(tabID)`.

## The math (integer cents, exact to the cent)

- **Equal split with snapshot.** An expense is split among the members in the tab at that moment. Joining later is not retroactive — a late joiner owes nothing for earlier expenses. Members are append-only, so each expense only stores how many members it was split among.
- **Remainder rule.** `share = amount / members`, and the leftover cents (always fewer than the member count) go one each to the first members in join order. Example: 1000 cents split 3 ways is 334 / 333 / 333. Shares always sum to the exact amount — no cent is created or lost.
- **Net balance.** `net = paid − share + confirmed paid out − confirmed received`. Every tab's nets sum to exactly zero at all times.
- **Settlement plan.** Greedy: match the largest debtor with the largest creditor, repeat; ties break by join order, so the plan is deterministic. Each line zeroes at least one person, so the plan never needs more than *(members with a nonzero balance − 1)* payments.
- **No over-settlement.** `ConfirmReceipt` rejects any amount above what the creditor is owed or the debtor owes, so a confirmation can never push anyone past zero or create a reverse debt.
- **Bounds.** 2–20 members per tab, at most 200 expenses per tab, one expense at most 1,000,000.00 in the currency label. Titles, nicknames, and descriptions are single-line and length-limited; the board escapes markdown. Every state change emits an event (`TabCreated`, `MemberJoined`, `ExpenseAdded`, `TabClosed`, `SettlementConfirmed`).

Worked example: Fang pays USD 90.00 for hotpot (3 members, 30.00 each), then Amy pays USD 10.00 for a taxi (shares 3.34 / 3.33 / 3.33). Nets: Fang +56.66, Amy −23.33, Ben −33.33. Plan: **Ben pays Fang USD 33.33**, then **Amy pays Fang USD 23.33**. Two payments settle three people.

## Trust model and limitations

- Expenses are self-reported by the payer; the realm cannot verify a receipt. SplitTab fits groups that trust each other but want one shared, tamper-evident record — the creator can close the tab to freeze the final bill.
- A creditor could refuse to confirm a payment they received; that dispute stays off-chain, exactly as with cash. The record at least makes the claim and the balance public to the group.
- Everything is public: nicknames, amounts, and descriptions are visible to anyone. Use nicknames, not real names, if that matters.
- Equal splits only — no per-person shares, itemized bills, or subgroups yet. Amounts are always hundredths of the label, even for zero-decimal currencies.
- No member removal or leaving: balances would be ambiguous mid-tab. Open a new tab for a new group or a new trip.

## Deployment

- Network: Gno.land testnet Onyx (`onyx-1`)
- Package: `gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/splittab`
- Live board: [after deploy] https://onyx.testnets.gno.land/r/g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt/splittab
- Deployer: `g14j8ry626pkr5yjg5j3hfmyxce2mrxng0y05jnt`

> The live link goes active after the testnet deployment transaction. Mainnet deployment follows the Gnome Tavern process if the build passes initial screening and receives deployment GNOT.

## Run the tests

Requires the Gno toolchain:

```sh
curl -fsSL https://raw.githubusercontent.com/gnolang/gno/master/misc/install.sh | sh
gno test -v .
```

The suite covers the full flow (create → join → expenses with a remainder cent → greedy plan → close → partial and full receipt confirmations → settled), snapshot splits for late joiners, and the validation rules (full/closed tabs, duplicate joins and nicknames, non-member expenses, non-creator close, overpay and self confirmations).

## Deploy it yourself

```sh
gnokey add dev
# Fund the address at https://faucet.gno.land (Onyx testnet)
# Set the module path in gnomod.toml to gno.land/r/<your-g1-address>/splittab
gnokey maketx addpkg \
  -pkgpath "gno.land/r/<your-g1-address>/splittab" \
  -pkgdir . \
  -gas-fee 5000ugnot -gas-wanted 5000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 dev
```

Seed the demo tab (each member calls from their own key):

```sh
# Creator: open "Team Dinner" in USD, up to 3 members
gnokey maketx call -pkgpath "gno.land/r/<your-g1-address>/splittab" \
  -func CreateTab -args "Team Dinner" -args "USD" -args "Fang" -args 3 \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 dev

# Amy and Ben join from their own keys
gnokey maketx call -pkgpath "gno.land/r/<your-g1-address>/splittab" \
  -func JoinTab -args 1 -args "Amy" \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 amy

# Fang records the USD 90.00 hotpot (9000 cents); Amy records the taxi
gnokey maketx call -pkgpath "gno.land/r/<your-g1-address>/splittab" \
  -func AddExpense -args 1 -args "Hotpot" -args 9000 \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 dev

# After Ben pays Fang outside the realm, Fang confirms receipt
gnokey maketx call -pkgpath "gno.land/r/<your-g1-address>/splittab" \
  -func ConfirmReceipt -args 1 -args "<ben-g1-address>" -args 3333 \
  -gas-fee 2000ugnot -gas-wanted 2000000 \
  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 dev
```

## Why on-chain?

A shared tab is a fairness and memory problem. In a group chat, the record scrolls away and anyone can claim a different number. In a realm, the expenses, the split rule, and the settlement plan are the same public object: the math is enforced by the code, the history is append-only, and nobody needs an account with a bill-splitting company or has to hand it their contacts. The realm deliberately never touches money — it only makes "who owes whom" undeniable.

## Roadmap

- Custom shares (percentages or fixed amounts) and itemized expenses
- Subgroup splits ("only the four of us had drinks")
- Receipt links attached to expenses, CSV export of a closed tab
- A friendly web page over the board with wallet calls and reminders

## License

MIT
