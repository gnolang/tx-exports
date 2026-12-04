# SplitBill Tavern — realm

Stateful realm implementing the SplitBill Tavern flow: parties (tables),
shared expenses, net balances, escrow pay-in and distribution.

Public functions:

- `CreateParty(name) int` — open a table, become host + first member
- `JoinParty(id)` — join an open table
- `AddExpense(id, amount, memo, participants)` — record a fronted expense;
  `participants` is a comma-separated member list, `""` means everyone
- `PayShare(id)` — debtor pays their exact remaining share into the pot
  (attach the amount as the tx send)
- `Distribute(id)` — once the pot covers all debt, pay every creditor
- `CloseParty(id)` — host closes a square table
- `GetParty(id)`, `GetBalances(id)`, `GetSettlement(id)`, `PartyCount()`
- `Render(path)` — the public split board (`""` = all tables,
  `party/<id>` = one table)

The netting math lives in `gno.land/p/g17tyclpp2dmgf4wgyu6h3e2kwgwhukugp5jdr0s/splitbillcalc`.
