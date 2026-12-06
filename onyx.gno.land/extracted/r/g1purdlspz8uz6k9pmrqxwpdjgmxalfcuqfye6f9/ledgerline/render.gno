package ledgerline

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("shop/{addr}", renderShop)
	router.HandleFunc("shop/{addr}/{handle}", renderCustomer)
	router.HandleFunc("wallet/{addr}", renderWallet)
}

// Render serves the realm's pages in gnoweb.
func Render(path string) string {
	return router.Render(path)
}

func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	var b strings.Builder
	b.WriteString("# Ledgerline\n\n")
	b.WriteString("**The credit book every market stall keeps, now one both sides can trust.**\n\n")
	b.WriteString("Traders across Africa sell on credit every day and write it in a notebook. ")
	b.WriteString("When the notebook is lost, or the customer remembers a smaller number, the money is gone. ")
	b.WriteString("Ledgerline puts that book on Gno.land: the trader records each credit and payment, ")
	b.WriteString("and the customer confirms or disputes it from their own wallet. ")
	b.WriteString("Every confirmed repayment builds a credit history the customer can carry to any shop.\n\n")

	var nShops, nCustomers, nWallets int
	shops.Iterate("", "", func(_ string, v any) bool {
		nShops++
		nCustomers += v.(*Shop).Customers.Size()
		return false
	})
	nWallets = wallets.Size()
	var nConfirmed, nDisputed int
	entries.Iterate("", "", func(_ string, v any) bool {
		switch v.(*Entry).Status {
		case Confirmed:
			nConfirmed++
		case Disputed:
			nDisputed++
		}
		return false
	})

	b.WriteString("## On the book so far\n\n")
	b.WriteString("| Shops | Customers | Linked wallets | Entries | Confirmed | Disputed |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	b.WriteString("| " + itoa(nShops) + " | " + itoa(nCustomers) + " | " + itoa(nWallets) + " | " +
		itoa(entries.Size()) + " | " + itoa(nConfirmed) + " | " + itoa(nDisputed) + " |\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Trader:** [open a shop](" + txlink.Call("OpenShop", "currency", "NGN") + "), then [add a customer](" + txlink.Call("AddCustomer") + ").\n")
	b.WriteString("2. **Trader:** [record a credit](" + txlink.Call("RecordCredit") + ") when goods leave the stall, and [record a payment](" + txlink.Call("RecordPayment") + ") when money comes back.\n")
	b.WriteString("3. **Customer:** [confirm](" + txlink.Call("ConfirmEntry") + ") or [dispute](" + txlink.Call("DisputeEntry") + ") each entry from the linked wallet. Disputed entries stop counting until the trader fixes them.\n")
	b.WriteString("4. **Anyone:** open `" + base() + ":wallet/<address>` to see a customer's credit history across every shop.\n\n")

	if nShops > 0 {
		b.WriteString("## Shops\n\n")
		b.WriteString("| Shop | Customers | Still owed |\n|---|---|---|\n")
		shops.Iterate("", "", func(_ string, v any) bool {
			s := v.(*Shop)
			var owed int64
			s.Customers.Iterate("", "", func(_ string, cv any) bool {
				owed += customerTotals(cv.(*Customer)).Owed
				return false
			})
			b.WriteString("| [" + sanitize.InlineText(s.Name) + "](" + base() + ":shop/" + s.Owner.String() + ") | " +
				itoa(s.Customers.Size()) + " | " + money(s.Currency, owed) + " |\n")
			return false
		})
		b.WriteString("\n")
	}
	res.Write(b.String())
}

func renderShop(res *mux.ResponseWriter, req *mux.Request) {
	addr := req.GetVar("addr")
	s := getShop(address(addr))
	if s == nil {
		res.Write("# Shop not found\n\nNo shop is open at " + sanitize.InlineCode(addr) + ".\n\n[Back](" + base() + ")\n")
		return
	}
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(s.Name) + "\n\n")
	b.WriteString("Owner " + sanitize.InlineCode(s.Owner.String()) + " · open since " + s.Opened.Format("2 Jan 2006") + " · [all shops](" + base() + ")\n\n")
	if s.Clerks.Size() > 0 {
		var cl []string
		s.Clerks.Iterate("", "", func(k string, _ any) bool {
			cl = append(cl, sanitize.InlineCode(k)+" ([revoke]("+txlink.Call("RevokeClerk", "clerk", k)+"))")
			return false
		})
		b.WriteString("Clerks: " + strings.Join(cl, ", ") + " · ")
	}
	b.WriteString("[Authorize a clerk](" + txlink.Call("AuthorizeClerk") + "), such as the OjaLine phone line, to record for you.\n\n")

	type row struct {
		c *Customer
		t totals
	}
	var rows []row
	var owed, repaid int64
	s.Customers.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Customer)
		t := customerTotals(c)
		rows = append(rows, row{c, t})
		owed += t.Owed
		repaid += t.Repaid
		return false
	})
	// biggest debts first
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].t.Owed > rows[j-1].t.Owed; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}

	b.WriteString("**Still owed:** " + money(s.Currency, owed) + " · **Collected:** " + money(s.Currency, repaid) + "\n\n")
	b.WriteString("[+ Add customer](" + txlink.Call("AddCustomer") + ") · [+ Record credit](" + txlink.Call("RecordCredit") +
		") · [+ Record payment](" + txlink.Call("RecordPayment") + ")\n\n")

	if len(rows) == 0 {
		b.WriteString("_No customers yet._\n")
		res.Write(b.String())
		return
	}
	b.WriteString("## Customers\n\n")
	b.WriteString("| Customer | Owes | Repaid | Wallet | Pending | Disputed |\n|---|---|---|---|---|---|\n")
	for _, r := range rows {
		wallet := "not linked"
		if r.c.Wallet != "" {
			wallet = "linked"
		}
		b.WriteString("| [" + sanitize.InlineText(r.c.Name) + "](" + base() + ":shop/" + s.Owner.String() + "/" + r.c.Handle + ") | " +
			money(s.Currency, r.t.Owed) + " | " + money(s.Currency, r.t.Repaid) + " | " + wallet + " | " +
			itoa(r.t.Pending) + " | " + itoa(r.t.Disputed) + " |\n")
	}

	b.WriteString("\n## Latest entries\n\n")
	writeEntries(&b, s, s.Entries, 10, true)
	res.Write(b.String())
}

func renderCustomer(res *mux.ResponseWriter, req *mux.Request) {
	addr := req.GetVar("addr")
	s := getShop(address(addr))
	if s == nil {
		res.Write("# Shop not found\n")
		return
	}
	c, _ := s.Customers.Get(req.GetVar("handle")).(*Customer)
	if c == nil {
		res.Write("# Customer not found\n\n[Back to shop](" + base() + ":shop/" + addr + ")\n")
		return
	}
	t := customerTotals(c)
	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(c.Name) + " at " + sanitize.InlineText(s.Name) + "\n\n")
	b.WriteString("[Back to shop](" + base() + ":shop/" + s.Owner.String() + ")\n\n")
	b.WriteString("| Owes now | Taken on credit | Repaid | Confirmed | Pending | Disputed |\n|---|---|---|---|---|---|\n")
	b.WriteString("| **" + money(s.Currency, t.Owed) + "** | " + money(s.Currency, t.Credit) + " | " + money(s.Currency, t.Repaid) + " | " +
		itoa(t.Confirmed) + " | " + itoa(t.Pending) + " | " + itoa(t.Disputed) + " |\n\n")
	if c.Wallet != "" {
		b.WriteString("Wallet " + sanitize.InlineCode(c.Wallet.String()) + " · [credit history](" + base() + ":wallet/" + c.Wallet.String() + ")\n\n")
	} else {
		b.WriteString("No wallet linked yet, so entries can't be confirmed. [Link one](" +
			txlink.Call("LinkWallet", "handle", c.Handle) + ")\n\n")
	}
	b.WriteString("[+ Record credit](" + txlink.Call("RecordCredit", "handle", c.Handle) + ") · [+ Record payment](" +
		txlink.Call("RecordPayment", "handle", c.Handle) + ")\n\n")
	b.WriteString("## Statement\n\n")
	writeEntries(&b, s, c.Entries, 50, false)
	res.Write(b.String())
}

func renderWallet(res *mux.ResponseWriter, req *mux.Request) {
	addr := req.GetVar("addr")
	w := address(addr)
	var b strings.Builder
	b.WriteString("# Credit history\n\n")
	b.WriteString("Wallet " + sanitize.InlineCode(addr) + "\n\n")
	links, _ := wallets.Get(w.String()).(*avl.Tree)
	if links == nil {
		b.WriteString("_No shop has linked this wallet yet._\n")
		res.Write(b.String())
		return
	}
	h := CreditHistory(w)
	b.WriteString("| Shops | Confirmed entries | Disputed | Pending |\n|---|---|---|---|\n")
	b.WriteString("| " + itoa(h.Shops) + " | " + itoa(h.Confirmed) + " | " + itoa(h.Disputed) + " | " + itoa(h.Pending) + " |\n\n")
	if h.Borrowed > 0 {
		pct := h.Repaid * 100 / h.Borrowed
		if pct > 100 {
			pct = 100
		}
		b.WriteString("**Repaid " + strconv.FormatInt(pct, 10) + "% of confirmed credit.**\n\n")
	}
	b.WriteString("| Shop | Owes | Repaid |\n|---|---|---|\n")
	links.Iterate("", "", func(key string, _ any) bool {
		c := customerByLink(key)
		if c == nil {
			return false
		}
		shopAddr := key[:len(key)-len(c.Handle)-1]
		s := getShop(address(shopAddr))
		t := customerTotals(c)
		b.WriteString("| [" + sanitize.InlineText(s.Name) + "](" + base() + ":shop/" + shopAddr + "/" + c.Handle + ") | " +
			money(s.Currency, t.Owed) + " | " + money(s.Currency, t.Repaid) + " |\n")
		return false
	})
	b.WriteString("\nThe customer can [confirm](" + txlink.Call("ConfirmEntry") + ") or [dispute](" + txlink.Call("DisputeEntry") + ") any pending entry.\n")
	res.Write(b.String())
}

func writeEntries(b *strings.Builder, s *Shop, ids []uint64, limit int, showCustomer bool) {
	if len(ids) == 0 {
		b.WriteString("_Nothing recorded yet._\n")
		return
	}
	if showCustomer {
		b.WriteString("| # | Date | Customer | Type | Amount | Note | Status |\n|---|---|---|---|---|---|---|\n")
	} else {
		b.WriteString("| # | Date | Type | Amount | Note | Status |\n|---|---|---|---|---|---|\n")
	}
	n := 0
	for i := len(ids) - 1; i >= 0 && n < limit; i-- {
		e := getEntry(ids[i])
		n++
		kind := "Credit"
		if e.Kind == Payment {
			kind = "Payment"
		}
		line := "| " + idStr(e.ID) + " | " + e.At.Format("2 Jan") + " | "
		if showCustomer {
			line += e.Customer + " | "
		}
		note := sanitize.InlineText(e.Note)
		if e.Via != "" {
			note += " _(via clerk " + shortAddr(e.Via) + ")_"
		}
		line += kind + " | " + money(s.Currency, e.Amount) + " | " + note + " | " + statusLabel(e) + " |\n"
		b.WriteString(line)
	}
}

func statusLabel(e *Entry) string {
	switch e.Status {
	case Confirmed:
		return "confirmed"
	case Disputed:
		return "disputed: " + sanitize.InlineText(e.Reason)
	case Cancelled:
		return "~~cancelled~~"
	}
	return "pending"
}

func itoa(n int) string { return strconv.Itoa(n) }

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "…" + s[len(s)-4:]
}

// money formats 45000 as "₦45,000".
func money(currency string, n int64) string {
	neg := n < 0
	if neg {
		n = -n
	}
	digits := strconv.FormatInt(n, 10)
	var out []byte
	for i := 0; i < len(digits); i++ {
		if i > 0 && (len(digits)-i)%3 == 0 {
			out = append(out, ',')
		}
		out = append(out, digits[i])
	}
	prefix := currency + " "
	switch currency {
	case "NGN":
		prefix = "₦"
	case "GHS":
		prefix = "GH₵"
	case "KES":
		prefix = "KSh "
	}
	s := prefix + string(out)
	if neg {
		s = "-" + s
	}
	return s
}
