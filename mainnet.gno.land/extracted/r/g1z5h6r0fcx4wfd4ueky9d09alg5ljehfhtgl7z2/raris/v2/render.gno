package raris

import (
	"strconv"
	"strings"
)

const pageSize = 12

func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderMarket(0)
	}
	parts := strings.Split(path, "/")
	if len(parts) != 2 {
		return "Page unavailable. Use the realm homepage to find markets and treasury activity."
	}
	if parts[0] == "strategy" {
		return renderStrategy(parts[1])
	}
	if parts[0] == "treasury" {
		return renderVault(address(parts[1]))
	}
	id, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil || id < 0 {
		return "Enter a valid page or activity ID."
	}
	switch parts[0] {
	case "markets":
		if id <= int64(len(strategyIDs)) {
			return renderMarket(int(id))
		}
	case "run":
		return renderRun(id)
	case "order":
		return renderOrder(id)
	}
	return "Page unavailable."
}

func renderMarket(offset int) string {
	var out strings.Builder
	out.WriteString("# Raris\n\nResearch strategies, manage a GNOT treasury, and settle limit orders.\n\n")
	out.WriteString("GnoSwap orders settle in wrapped GNOT. Demo markets settle in native GNOT using operator quotes.\n\n")
	out.WriteString("Open a wallet dashboard at `:treasury/YOUR_GNO_ADDRESS`. See a market and its report prices at `:strategy/ID`. View callable functions with `$help`.\n\n")
	out.WriteString("## Strategy markets\n\n")
	if len(strategyIDs) == 0 {
		out.WriteString("No strategy markets have been listed.")
		return out.String()
	}
	out.WriteString("| ID | Strategy | Advertised yield (bps) | Venue | Bid | Ask | Status |\n| --- | --- | ---: | --- | ---: | ---: | --- |\n")
	at := now()
	for i := offset; i < len(strategyIDs) && i < offset+pageSize; i++ {
		id := strategyIDs[i]
		s := strategies[id]
		prefix := "| " + id + " | " + s.title + " | " + number(s.yield)
		if s.swapToken != "" {
			status := "enabled"
			if !s.enabled {
				status = "disabled"
			}
			out.WriteString(prefix + " | GnoSwap | — | — | " + status + " |\n")
			continue
		}
		status := "stale"
		if currentQuote(s, at) {
			status = "current"
		} else if !s.enabled {
			status = "disabled"
		}
		out.WriteString(prefix + " | Demo | " + number(s.quote.bid) + " | " + number(s.quote.ask) + " | " + status + " |\n")
	}
	if offset+pageSize < len(strategyIDs) {
		out.WriteString("\nNext page `:markets/" + number(int64(offset+pageSize)) + "`.\n")
	}
	return out.String()
}

func renderStrategy(id string) string {
	s := strategies[id]
	if s == nil {
		return "Strategy unavailable."
	}
	var out strings.Builder
	out.WriteString("# " + s.title + "\n\nStrategy `" + id + "` · Operator `" + string(s.operator) + "`.\n\n")
	out.WriteString("Advertised yield " + number(s.yield) + " bps.\n\n")
	at := now()
	if s.swapToken != "" {
		wrapped, units := poolBalances(s)
		out.WriteString("GnoSwap pool `" + s.poolPath + "`. Pool balances are " +
			number(wrapped) + " wrapped base units and " + number(units) + " asset base units.\n\n")
		out.WriteString("Use `SwapQuote` to simulate the exact order size.\n\n")
	} else if currentQuote(s, at) {
		out.WriteString("Bid " + number(s.quote.bid) + " ugnot · Ask " + number(s.quote.ask) +
			" ugnot. Reserve " + number(s.reserve) + " ugnot.\n\n")
	} else {
		out.WriteString("No current quote.\n\n")
	}
	out.WriteString("## Available research\n\n")
	out.WriteString("| Type | Price (ugnot) | Publisher | Revision |\n| --- | ---: | --- | ---: |\n")
	for _, kind := range evidenceKinds {
		r := s.reports[kind]
		if r.revision != 0 && r.publisher == s.providers[kind] && r.expires > at {
			out.WriteString("| " + kind + " | " + number(r.cost) + " | `" + string(r.publisher) + "` | " + number(r.revision) + " |\n")
		}
	}
	return out.String()
}

func renderVault(owner address) string {
	v := vaults[owner]
	if v == nil {
		return "# Treasury\n\nThis wallet has no treasury in Raris."
	}
	var out strings.Builder
	out.WriteString("# Raris treasury\n\nWallet `" + string(owner) + "`.\n\n")
	out.WriteString("| Balance (ugnot) | Spent today (ugnot) | Daily limit (ugnot) | Paused |\n| ---: | ---: | ---: | --- |\n")
	out.WriteString("| " + number(v.balance) + " | " + number(spendToday(v, now())) + " | " +
		number(v.limits.daily) + " | " + strconv.FormatBool(v.paused) + " |\n\n")
	out.WriteString("Wrapped balance " + number(v.wrapped) + " base units.\n\n")
	out.WriteString("Allocation limit " + number(v.limits.allocation) + " ugnot. Research limit " +
		number(v.limits.research) + " ugnot per run. Agent approval threshold " + number(v.limits.approval) + " ugnot.\n\n")
	out.WriteString("Maximum risk " + number(v.limits.maxRisk) + "/100. Minimum confidence " +
		number(v.limits.minConfidence) + "/100.\n\n")
	if v.agent != "" {
		out.WriteString("Delegated agent `" + string(v.agent) + "`.\n\n")
	}
	out.WriteString("## Positions\n\n")
	if len(v.strategyIDs) == 0 {
		out.WriteString("No strategies configured.\n")
	}
	for _, id := range v.strategyIDs {
		if v.positions[id] > 0 || v.allowed[id] {
			out.WriteString("- " + id + " · " + number(v.positions[id]) + " units · " +
				number(v.allocated[id]) + " ugnot allocated · allowed " + strconv.FormatBool(v.allowed[id]) + "\n")
		}
	}
	out.WriteString("\n## Recent research\n\n")
	if len(v.runIDs) == 0 {
		out.WriteString("No runs recorded.\n")
	}
	for i := len(v.runIDs) - 1; i >= 0 && i >= len(v.runIDs)-pageSize; i-- {
		id := v.runIDs[i]
		out.WriteString("- `:run/" + number(id) + "` · " + outcome(runs[id]) + "\n")
	}
	out.WriteString("\n## Recent orders\n\n")
	if len(v.orderIDs) == 0 {
		out.WriteString("No orders recorded.\n")
	}
	for i := len(v.orderIDs) - 1; i >= 0 && i >= len(v.orderIDs)-pageSize; i-- {
		id := v.orderIDs[i]
		o := orders[id]
		out.WriteString("- `:order/" + number(id) + "` · " + o.side + " " + o.strategy + " · " + orderStatus(o) + "\n")
	}
	return out.String()
}

func outcome(d *decision) string {
	if d.choice == "" {
		return "abstained"
	}
	return "recommended " + d.choice
}

func renderRun(id int64) string {
	d := runs[id]
	if d == nil {
		return "Research run unavailable."
	}
	var out strings.Builder
	out.WriteString("# Research run " + number(id) + "\n\nWallet `" + string(d.owner) + "`. " +
		outcome(d) + ". Spent " + number(d.spent) + " of " + number(d.budget) + " ugnot.\n\n")
	out.WriteString("| Strategy | Risk | Confidence | Result |\n| --- | ---: | ---: | --- |\n")
	for _, a := range d.assessments {
		out.WriteString("| " + a.id + " | " + number(a.risk) + " | " + number(a.confidence) + " | " + a.reason + " |\n")
	}
	for _, a := range d.assessments {
		if a.wrappedReserve > 0 && a.tokenReserve > 0 {
			out.WriteString("\nGnoSwap pool snapshot for " + a.id + " held " +
				number(a.wrappedReserve) + " wrapped base units and " + number(a.tokenReserve) + " asset base units.\n")
		}
	}
	out.WriteString("\n## Paid evidence receipts\n\n")
	for _, r := range d.receipts {
		out.WriteString("- " + r.strategy + " · " + r.kind + " revision " + number(r.report.revision) +
			" · " + number(r.report.cost) + " ugnot to `" + string(r.report.publisher) + "` · score " +
			number(r.report.value) + " · " + r.report.note + "\n")
	}
	return out.String()
}

func orderStatus(o *order) string {
	if o.status == "open" && now() >= o.expires {
		return "expired"
	}
	return o.status
}

func renderOrder(id int64) string {
	o := orders[id]
	if o == nil {
		return "Order unavailable."
	}
	var out strings.Builder
	s := strategies[o.strategy]
	limitUnit := " ugnot per unit"
	if s.swapToken != "" {
		limitUnit = " wrapped base units total"
	}
	out.WriteString("# Limit order " + number(id) + "\n\n" + o.side + " " + number(o.units) + " " + o.strategy +
		" units. Limit " + number(o.limit) + limitUnit + ". Status **" + orderStatus(o) + "**.\n\n")
	out.WriteString("Owner `" + string(o.owner) + "`. Submitted by `" + string(o.signer) + "`.\n\n")
	if o.runID != 0 {
		out.WriteString("Research `:run/" + number(o.runID) + "`. Explicit owner approval " +
			strconv.FormatBool(o.approved) + ".\n\n")
	}
	if o.status == "filled" {
		if s.swapToken != "" {
			out.WriteString("Swapped " + number(o.units) + " base units of `" + s.swapToken +
				"` for " + number(o.settled) + " wrapped base units.\n\n")
		} else {
			out.WriteString("Filled at " + number(o.fillPrice) + " ugnot per unit. Settled " + number(o.settled) + " ugnot.\n\n")
		}
		out.WriteString("Executor `" + string(o.executor) + "`.\n")
	}
	return out.String()
}

// ReceiptCSV returns the immutable payment records for the given run.
func ReceiptCSV(id int64) string {
	d := runs[id]
	if d == nil {
		return ""
	}
	var out strings.Builder
	out.WriteString("run,strategy,kind,revision,publisher,ugnot,score,valid_until_unix,note\n")
	for _, r := range d.receipts {
		out.WriteString(number(id) + "," + r.strategy + "," + r.kind + "," + number(r.report.revision) + "," +
			string(r.report.publisher) + "," + number(r.report.cost) + "," + number(r.report.value) + "," +
			number(r.report.expires) + "," + strconv.Quote(r.report.note) + "\n")
	}
	return out.String()
}
