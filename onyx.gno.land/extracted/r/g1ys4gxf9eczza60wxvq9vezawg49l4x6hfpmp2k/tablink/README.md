# TabLink realm

Invoice tabs with on-chain escrow for Gno.land (Onyx testnet, Gnome Tavern
Hackathon). Seller creates a tab, buyer pays into escrow (partials allowed,
overpayment aborts), status flips to PAID only at full payment, seller
releases; expired unpaid tabs refund each payer.

Functions: `CreateInvoice(item, amountUgnot, expirySeconds, buyer)`, `Pay(id)`
with `-send`, `Release(id)`, `Cancel(id)`, `Refund(id)`, `GetInvoice(id)`,
`Stats()`, `Render(path)` (board / `invoice/<id>` / `help`).

Full docs, tests and demo: https://github.com/gempal007/tablink
