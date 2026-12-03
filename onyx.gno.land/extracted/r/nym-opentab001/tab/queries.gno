package tab

import (
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Read-only functions. Agents call these with a query (vm/qeval, or
// gno_eval in gnomcp); they cost nothing and change nothing.

// CanPay is a dry run of Pay. An agent should call it before paying:
// it answers with the same verdict Pay would give right now, PAY, ASK or
// BLOCK, plus the reason, without recording a strike.
func CanPay(id uint64, to address, amount int64) (verdict string, reason string) {
	t := getTab(id)
	if amount <= 0 {
		return VerdictBlock, "amount must be positive (in ugnot)"
	}
	v, _, r := check(t, to, amount, now())
	return v, r
}

// Status returns the numbers an agent needs to plan its spending.
// leftToday is -1 when there is no 24h limit.
func Status(id uint64) (balance, leftToday, maxPerPayment int64, frozen bool, strikes int) {
	t := getTab(id)
	return t.Balance, t.leftInWindow(now()), t.MaxPerPayment, t.Frozen, t.Strikes
}

// Rules returns the tab's rules in plain English, one per line.
func Rules(id uint64) string {
	t := getTab(id)
	var sb strings.Builder
	for _, r := range rulesOf(t) {
		sb.WriteString("- ")
		sb.WriteString(r.text)
		sb.WriteString("\n")
	}
	return sb.String()
}

// IsPayee reports whether `to` is on the tab's allowlist.
func IsPayee(id uint64, to address) bool {
	return getTab(id).payees.Has(to.String())
}

// TabsOfAgent lists the ids of the tabs an agent can spend from, as a
// comma-separated string.
func TabsOfAgent(agent address) string { return idsWithPrefix(byAgent, agent.String()+"/") }

// TabsOfOwner lists the ids of the tabs an owner holds.
func TabsOfOwner(owner address) string { return idsWithPrefix(byOwner, owner.String()+"/") }

// Fee returns the fee for new tabs in basis points, and where fees go.
func Fee() (bps int64, to address) { return feeBps, treasury }

// rule is one line of a tab's policy, in English, with the RULE marker
// that enforces it.
type rule struct {
	key  string
	text string
	on   bool
}

func rulesOf(t *Tab) []rule {
	out := []rule{}
	if t.MaxPerPayment > 0 {
		out = append(out, rule{"max", "No single payment over **" + gnot(t.MaxPerPayment) + "**.", true})
	} else {
		out = append(out, rule{"max", "No limit per payment.", false})
	}
	if t.DailyLimit > 0 {
		out = append(out, rule{"daily", "At most **" + gnot(t.DailyLimit) + "** in any 24 hours.", true})
	} else {
		out = append(out, rule{"daily", "No 24 hour limit.", false})
	}
	if t.AnyPayee {
		out = append(out, rule{"payee", "May pay **any address** (allowlist off).", false})
	} else {
		out = append(out, rule{"payee", "Only pays the **" + itoa(int64(t.payees.Size())) + " approved payees** below.", true})
	}
	if t.AskAbove > 0 {
		out = append(out, rule{"ask", "Anything over **" + gnot(t.AskAbove) + "** waits for the owner to approve it.", true})
	} else {
		out = append(out, rule{"ask", "Never waits for approval.", false})
	}
	if !t.ExpiresAt.IsZero() {
		out = append(out, rule{"expiry", "Stops paying at **" + t.ExpiresAt.UTC().Format("Jan 2, 2006 15:04 UTC") + "**.", true})
	} else {
		out = append(out, rule{"expiry", "Never expires.", false})
	}
	if t.Tripwire > 0 {
		out = append(out, rule{"tripwire", "Freezes itself after **" + itoa(int64(t.Tripwire)) + " refused payments in a row**.", true})
	} else {
		out = append(out, rule{"tripwire", "Tripwire off.", false})
	}
	out = append(out, rule{"self", "The agent can never pay itself.", true})
	out = append(out, rule{"frozen", "The owner or the agent can freeze it at any moment; only the owner can unfreeze it.", true})
	return out
}

func idsWithPrefix(tree *avl.Tree, prefix string) string {
	ids := []string{}
	tree.Iterate(prefix, prefix+"~", func(key string, _ any) bool {
		ids = append(ids, trimZeros(key[len(prefix):]))
		return false
	})
	return strings.Join(ids, ",")
}

func trimZeros(s string) string {
	for len(s) > 1 && s[0] == '0' {
		s = s[1:]
	}
	return s
}
