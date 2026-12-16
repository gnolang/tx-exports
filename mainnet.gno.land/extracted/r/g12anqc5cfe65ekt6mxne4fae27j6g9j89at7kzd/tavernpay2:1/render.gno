// Render() — the gnoweb page for TavernPay v2. Judges browse this without a wallet.
// All user-supplied strings (memo, name, reason) are sanitized; path segments
// are never passed to balance lookups.

package tavernpay2

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// formatGNOT renders ugnot as "X.XXXXXX GNOT".
func formatGNOT(amount int64) string {
	whole := amount / ugnotPerGNOT
	frac := amount % ugnotPerGNOT
	if frac < 0 {
		frac = -frac
	}
	return ufmt.Sprintf("%d.%06d GNOT", whole, frac)
}

func formatUnix(ts int64) string {
	if ts == 0 {
		return "-"
	}
	return strconv.FormatInt(ts, 10)
}

// Render returns Markdown for the realm's gnoweb page.
// Paths: "" (home), "invoice/<id>", "agents", "receipts".
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	parts := strings.Split(path, "/")
	switch parts[0] {
	case "invoice":
		if len(parts) == 2 {
			id, err := strconv.ParseInt(parts[1], 10, 64)
			if err == nil {
				if v := invoices.Get(padID(id)); v != nil {
					return renderInvoice(v.(*Invoice))
				}
			}
			return "# TavernPay\n\nInvoice not found.\n"
		}
	case "agents":
		return renderAgents()
	case "receipts":
		return renderReceipts()
	}
	return "# TavernPay\n\nUnknown page.\n"
}

func renderHome() string {
	s := GetStats()
	out := "# 🍺 TavernPay v2 — invoice + agent escrow on Gno\n\n"
	out += "Get paid in GNOT — humans send invoices, AI agents pay them autonomously, "
	out += "escrow releases on delivery, refunds on dispute, or splits by a bonded "
	out += "judge's basis-point ruling (for example 70/30).\n\n"
	out += "## Escrow\n\n"
	out += "- Realm balance: **" + formatGNOT(s.RealmBalance) + "**\n"
	out += "- Locked in escrow: " + formatGNOT(s.EscrowTotal) + "\n"
	out += "- Agent allowances: " + formatGNOT(s.AllowanceTotal) + "\n"
	out += "- Judge bonds locked: " + formatGNOT(s.BondTotal) + "\n\n"
	out += "## Invoices\n\n"
	out += "- Total: " + strconv.FormatInt(s.InvoiceCount, 10)
	out += " · Paid: " + strconv.FormatInt(s.PaidCount, 10)
	out += " · Disputed: " + strconv.FormatInt(s.DisputedCount, 10)
	out += " · Released: " + strconv.FormatInt(s.ReleasedCount, 10)
	out += " · Refunded: " + strconv.FormatInt(s.RefundedCount, 10)
	out += " · Settled (split): " + strconv.FormatInt(s.SettledCount, 10)
	out += " · Cancelled: " + strconv.FormatInt(s.CancelledCount, 10) + "\n"
	out += "- Agents registered: " + strconv.FormatInt(s.AgentCount, 10)
	out += " · Receipts: " + strconv.FormatInt(s.ReceiptCount, 10) + "\n\n"
	out += "### Latest invoices\n\n"
	list := ListInvoices(10)
	if len(list) == 0 {
		out += "No invoices yet.\n"
		return out
	}
	for _, inv := range list {
		out += "- #" + strconv.FormatInt(inv.ID, 10)
		out += " · " + formatGNOT(inv.Amount)
		out += " · " + inv.Status
		out += " · payee `" + string(inv.Creator) + "`"
		if inv.Memo != "" {
			out += " · “" + sanitize.InlineText(inv.Memo) + "”"
		}
		out += "\n"
	}
	return out
}

func renderInvoice(inv *Invoice) string {
	out := "# Invoice #" + strconv.FormatInt(inv.ID, 10) + "\n\n"
	out += "- Status: **" + inv.Status + "**\n"
	out += "- Amount: **" + formatGNOT(inv.Amount) + "**\n"
	out += "- Payee: `" + string(inv.Creator) + "`\n"
	out += "- Payer: `" + string(inv.Payer) + "`\n"
	if inv.Agent != "" {
		out += "- Paid by agent: `" + string(inv.Agent) + "`\n"
	}
	out += "- Judge: `" + string(inv.Judge) + "`\n"
	out += "- Appeal judge: `" + string(inv.AppealJudge) + "`\n"
	if inv.Memo != "" {
		out += "- Memo: “" + sanitize.InlineText(inv.Memo) + "”\n"
	}
	out += "- Created: " + formatUnix(inv.CreatedAt) + " · Expires: " + formatUnix(inv.ExpiresAt) + "\n"
	if inv.PaidAt != 0 {
		out += "- Paid: " + formatUnix(inv.PaidAt) + " · Release after: " + formatUnix(inv.ReleaseAfter) + "\n"
	}
	if inv.DisputedAt != 0 {
		out += "- Disputed: " + formatUnix(inv.DisputedAt)
		if inv.Reason != "" {
			out += " · Reason: “" + sanitize.InlineText(inv.Reason) + "”"
		}
		out += "\n"
	}
	if inv.Ruling != "" {
		out += "- Ruling: **" + inv.Ruling + "** · buyer " + strconv.FormatInt(inv.BuyerBps, 10) +
			" bps / seller " + strconv.FormatInt(inv.SellerBps, 10) + " bps" +
			" · Appeal until: " + formatUnix(inv.AppealUntil) + "\n"
	}
	if inv.AppealOpened {
		out += "- Appeal: opened by `" + string(inv.AppealedBy) + "` · appeal judge must rule by " +
			formatUnix(inv.AppealRuleUntil) + "\n"
	}
	if inv.AppealRuled {
		out += "- Appeal ruling: buyer " + strconv.FormatInt(inv.AppealBuyerBps, 10) +
			" bps / seller " + strconv.FormatInt(inv.AppealSellerBps, 10) + " bps" +
			" · execute at/after " + formatUnix(inv.AppealExecuteAt) + "\n"
	}
	if inv.JudgeBond != 0 {
		out += "- Judge bond locked: " + formatGNOT(inv.JudgeBond) + "\n"
	}
	if inv.AppealJudgeBond != 0 {
		out += "- Appeal judge bond locked: " + formatGNOT(inv.AppealJudgeBond) + "\n"
	}
	if inv.Status == statusReleased || inv.Status == statusRefunded || inv.Status == statusSettled {
		if inv.SettledBuyer != 0 || inv.SettledSeller != 0 || inv.SettledJudgeFee != 0 {
			out += "- Ruling settlement: buyer " + formatGNOT(inv.SettledBuyer) +
				" · seller " + formatGNOT(inv.SettledSeller) +
				" · judge fee " + formatGNOT(inv.SettledJudgeFee) + "\n"
		}
	}
	return out
}

func renderAgents() string {
	out := "# TavernPay — agents\n\n"
	list := ListAgents(100)
	if len(list) == 0 {
		out += "No agents registered yet.\n"
		return out
	}
	for _, ag := range list {
		out += "- `" + string(ag.Agent) + "` · “" + sanitize.InlineText(ag.Name) + "”"
		out += " · owner `" + string(ag.Owner) + "`"
		out += " · limit " + formatGNOT(ag.SpendLimit)
		out += " · funded " + formatGNOT(ag.Funded)
		out += " · spent " + formatGNOT(ag.Spent)
		out += " · expires " + formatUnix(ag.Expiry)
		if ag.Revoked {
			out += " · **REVOKED**"
		}
		out += "\n"
	}
	return out
}

func renderReceipts() string {
	out := "# TavernPay — receipts\n\n"
	list := ListReceipts(10)
	if len(list) == 0 {
		out += "No payments yet.\n"
		return out
	}
	for _, r := range list {
		out += "- #" + strconv.FormatInt(r.ID, 10)
		out += " · invoice #" + strconv.FormatInt(r.InvoiceID, 10)
		out += " · " + formatGNOT(r.Amount)
		out += " · payer `" + string(r.Payer) + "`"
		if r.Agent != "" {
			out += " · via agent `" + string(r.Agent) + "`"
		}
		out += " · " + formatUnix(r.PaidAt) + "\n"
	}
	return out
}
