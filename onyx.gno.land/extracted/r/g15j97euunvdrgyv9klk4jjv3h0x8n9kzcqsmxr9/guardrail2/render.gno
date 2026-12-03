package guardrail2

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	gr "gno.land/p/g15j97euunvdrgyv9klk4jjv3h0x8n9kzcqsmxr9/guardrail2"
)

const maxHome = 10

// Render serves gnoweb:
//
//	""                              home: what it is, how to use it, latest policies
//	"p/<id>"                        one policy: rules, usage, activity log, dry-run
//	"p/<id>?to=<g1..>&amount=<n>"   the same page plus a dry-run verdict
//	"o/<g1...>"                     all policies of an owner
func Render(path string) string {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	switch {
	case route == "":
		return renderHome()
	case strings.HasPrefix(route, "p/"):
		return renderPolicy(strings.TrimPrefix(route, "p/"), query)
	case strings.HasPrefix(route, "o/"):
		return renderOwner(strings.TrimPrefix(route, "o/"))
	}
	return notFound("There is no page `" + gr.Inline(trim(route, 80)) + "`.")
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# 🛡️ Guardrail\n\n")
	b.WriteString("**A spending-policy registry for Gno.land.** Write down how much, how often and to whom you are willing to pay: ")
	b.WriteString("a per-payment cap, a budget per block window, a cooldown, an allow list, a block list, an expiry and a pause switch. ")
	b.WriteString("Wallets, bots and other realms ask Guardrail *\"may this payment go ahead?\"* and get a clear yes, or a stable reason code for the no.\n\n")
	b.WriteString("Guardrail never holds or moves coins. It is the shared, inspectable rulebook that payers consult before they send.\n\n")

	total, paused := 0, 0
	h := runtime.ChainHeight()
	policies.Iterate("", "", func(_ string, v interface{}) bool {
		total++
		if status(v.(*entry), h) != "ACTIVE" {
			paused++
		}
		return false
	})
	b.WriteString("**" + strconv.Itoa(total) + "** policies · **" + strconv.Itoa(total-paused) + "** active · block height **" + strconv.FormatInt(h, 10) + "**\n\n")

	b.WriteString("## How to use\n\n")
	b.WriteString("1. " + fnLink("Create a policy", "Create", "name", "", "denom", "ugnot", "perTx", "0", "windowBlocks", "0", "windowMax", "0", "cooldown", "0", "expiresAt", "0", "allowCSV", "", "blockCSV", "") + ". Use `0` for any rule you do not want.\n")
	b.WriteString("2. Optionally " + fnLink("name an operator", "SetOperator", "id", "", "operator", "") + " (a bot, a multisig or a realm) that may record spends but can never change the rules.\n")
	b.WriteString("3. Before paying, ask " + fnLink("Check", "Check", "id", "", "recipient", "", "amount", "") + ". Anyone can; nothing is recorded.\n")
	b.WriteString("4. After a payment passes, the owner or operator records it with " + fnLink("Spend", "Spend", "id", "", "recipient", "", "amount", "") + ". That meters the budget and writes the activity log.\n")
	b.WriteString("5. Something looks wrong? " + fnLink("Pause", "Pause", "id", "") + " stops everything at once; " + fnLink("Resume", "Resume", "id", "") + " lifts it.\n\n")

	b.WriteString("## Latest policies\n\n")
	if total == 0 {
		b.WriteString("_No policies yet._\n")
	}
	shown := 0
	for id := nextID - 1; id >= 1 && shown < maxHome; id-- {
		if e, ok := get(id); ok {
			b.WriteString("- " + policyLine(e, h) + "\n")
			shown++
		}
	}
	b.WriteString("\n## Reason codes\n\n")
	b.WriteString("Rules are checked in this order and the first failure wins: `PAUSED`, `EXPIRED`, `BAD_AMOUNT`, `BAD_RECIPIENT`, `BLOCKED`, `NOT_ALLOWED`, `OVER_TX_CAP`, `COOLDOWN`, `OVER_WINDOW`. A pass is `OK`.\n")
	b.WriteString("\n---\n\nTestnet registry. Guardrail enforces what callers record; it cannot stop a wallet that never asks. ")
	b.WriteString("Windows are tumbling (a fresh budget opens when the last one runs out), measured in block heights.\n")
	return b.String()
}

func renderPolicy(idStr, query string) string {
	id, err := strconv.Atoi(idStr)
	if err != nil || id < 1 {
		return notFound("`" + gr.Inline(trim(idStr, 20)) + "` is not a policy id.")
	}
	e, ok := get(id)
	if !ok {
		return notFound("There is no policy #" + strconv.Itoa(id) + ".")
	}
	p := e.P
	h := runtime.ChainHeight()
	var b strings.Builder
	b.WriteString(back())
	b.WriteString("\n# Policy #" + strconv.Itoa(id) + ": " + gr.Inline(p.Name) + "\n\n")
	b.WriteString(badge(e, h) + " · owner " + addrLink(p.Owner) + " · version " + strconv.Itoa(p.Version) + " · created at height " + strconv.FormatInt(p.CreatedAt, 10) + "\n\n")
	if p.Operator != "" {
		b.WriteString("Operator: " + addrLink(p.Operator) + " (can record spends, cannot edit)\n\n")
	}

	b.WriteString("## Rules\n\n")
	b.WriteString("| Rule | Value |\n|---|---|\n")
	b.WriteString("| Denom | `" + p.Denom + "` |\n")
	b.WriteString("| Per-payment cap | " + numOrNone(p.PerTxMax) + " |\n")
	if p.WindowBlocks > 0 {
		b.WriteString("| Window budget | " + strconv.FormatInt(p.WindowMax, 10) + " per " + strconv.FormatInt(p.WindowBlocks, 10) + " blocks (**" + strconv.FormatInt(gr.Remaining(p, e.U, h), 10) + "** left now) |\n")
	} else {
		b.WriteString("| Window budget | none |\n")
	}
	b.WriteString("| Cooldown | " + numOrNone(p.CooldownBlocks) + " blocks |\n")
	if p.ExpiresAt > 0 {
		b.WriteString("| Expires | after height " + strconv.FormatInt(p.ExpiresAt, 10) + " |\n")
	} else {
		b.WriteString("| Expires | never |\n")
	}
	b.WriteString("| Allow list | " + addrList(p.Allow, "anyone not blocked") + " |\n")
	b.WriteString("| Block list | " + addrList(p.Block, "nobody") + " |\n\n")

	b.WriteString("## Usage\n\n")
	b.WriteString("**" + strconv.Itoa(e.Allowed) + "** payments recorded, **" + strconv.Itoa(e.Denied) + "** refused.")
	if e.U.Count > 0 {
		b.WriteString(" Last recorded payment at height " + strconv.FormatInt(e.U.LastSpend, 10) + ".")
	}
	b.WriteString("\n\n")

	b.WriteString("## Dry run\n\n")
	b.WriteString("Ask the policy about a payment (nothing is recorded). Add `?to=<g1...>&amount=<n>` to this page's address, or call " +
		fnLink("Check", "Check", "id", strconv.Itoa(id), "recipient", "", "amount", "") + ".\n\n")
	if to, amt, ok := dryRunParams(query); ok {
		v := gr.Evaluate(p, e.U, to, amt, h)
		mark := "✅"
		if !v.Allowed {
			mark = "⛔"
		}
		b.WriteString(mark + " " + strconv.FormatInt(amt, 10) + " " + p.Denom + " to `" + trim(to, 50) + "` at height " + strconv.FormatInt(h, 10) + ": **" + gr.Inline(v.String()) + "**\n\n")
	}

	b.WriteString("## Activity log (latest " + strconv.Itoa(logCap) + ")\n\n")
	for i := len(e.Log) - 1; i >= 0; i-- {
		l := e.Log[i]
		b.WriteString("- h" + strconv.FormatInt(l.Height, 10) + " · `" + l.Kind + "` · " + addrLink(l.By) + " · " + gr.Inline(l.Text) + "\n")
	}
	b.WriteString("\nOwner actions: " + fnLink("Pause", "Pause", "id", strconv.Itoa(id)) + " · " + fnLink("Resume", "Resume", "id", strconv.Itoa(id)) +
		" · " + fnLink("Edit limits", "SetLimits", "id", strconv.Itoa(id), "perTx", "", "windowBlocks", "", "windowMax", "", "cooldown", "", "expiresAt", "") +
		" · " + fnLink("Edit lists", "SetLists", "id", strconv.Itoa(id), "allowCSV", "", "blockCSV", "") + "\n")
	return b.String()
}

func renderOwner(s string) string {
	if !strings.HasPrefix(s, "g1") || !address(s).IsValid() {
		return notFound("`" + gr.Inline(trim(s, 60)) + "` is not a valid address.")
	}
	var b strings.Builder
	b.WriteString(back())
	b.WriteString("\n# Policies of " + addrLink(address(s)) + "\n\n")
	v := byOwner.Get(s)
	if v == nil {
		b.WriteString("_This address owns no policies._\n")
		return b.String()
	}
	h := runtime.ChainHeight()
	for _, id := range v.([]int) {
		if e, ok := get(id); ok {
			b.WriteString("- " + policyLine(e, h) + "\n")
		}
	}
	return b.String()
}

// dryRunParams reads to=<g1..>&amount=<n> from a query string.
func dryRunParams(q string) (string, int64, bool) {
	to, amtS := "", ""
	for _, kv := range strings.Split(q, "&") {
		if strings.HasPrefix(kv, "to=") {
			to = strings.TrimPrefix(kv, "to=")
		} else if strings.HasPrefix(kv, "amount=") {
			amtS = strings.TrimPrefix(kv, "amount=")
		}
	}
	if to == "" || amtS == "" {
		return "", 0, false
	}
	amt, err := strconv.ParseInt(amtS, 10, 64)
	if err != nil {
		amt = 0 // reported as BAD_AMOUNT by Evaluate
	}
	return to, amt, true
}

func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land")
}

func fnLink(title, fn string, kv ...string) string {
	u := base() + "$help&func=" + fn
	for i := 0; i+1 < len(kv); i += 2 {
		u += "&" + kv[i] + "=" + kv[i+1]
	}
	return "[" + title + "](" + u + ")"
}

func policyLine(e *entry, h int64) string {
	p := e.P
	return badge(e, h) + " [#" + strconv.Itoa(p.ID) + " " + gr.Inline(p.Name) + "](" + base() + ":p/" + strconv.Itoa(p.ID) + ") by " + addrLink(p.Owner) + " · " + summary(p)
}

func summary(p *gr.Policy) string {
	var parts []string
	if p.PerTxMax > 0 {
		parts = append(parts, "≤"+strconv.FormatInt(p.PerTxMax, 10)+" per payment")
	}
	if p.WindowBlocks > 0 {
		parts = append(parts, strconv.FormatInt(p.WindowMax, 10)+"/"+strconv.FormatInt(p.WindowBlocks, 10)+" blocks")
	}
	if p.CooldownBlocks > 0 {
		parts = append(parts, "cooldown "+strconv.FormatInt(p.CooldownBlocks, 10))
	}
	if len(p.Allow) > 0 {
		parts = append(parts, strconv.Itoa(len(p.Allow))+" allowed")
	}
	if len(p.Block) > 0 {
		parts = append(parts, strconv.Itoa(len(p.Block))+" blocked")
	}
	if len(parts) == 0 {
		return "no rules"
	}
	return strings.Join(parts, " · ") + " " + p.Denom
}

func badge(e *entry, h int64) string {
	switch status(e, h) {
	case "PAUSED":
		return "**⏸ PAUSED**"
	case "EXPIRED":
		return "**⌛ EXPIRED**"
	}
	return "**🟢 ACTIVE**"
}

func addrLink(a address) string {
	return "[`" + short(string(a)) + "`](" + base() + ":o/" + string(a) + ")"
}

func addrList(l []address, empty string) string {
	if len(l) == 0 {
		return empty
	}
	parts := make([]string, 0, len(l))
	for _, a := range l {
		parts = append(parts, "`"+string(a)+"`")
	}
	return strings.Join(parts, "<br>")
}

func numOrNone(n int64) string {
	if n == 0 {
		return "none"
	}
	return strconv.FormatInt(n, 10)
}

func trim(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}

func back() string { return "[← Guardrail home](" + base() + ")\n" }

func notFound(msg string) string { return "# Not found\n\n" + msg + "\n\n" + back() }
