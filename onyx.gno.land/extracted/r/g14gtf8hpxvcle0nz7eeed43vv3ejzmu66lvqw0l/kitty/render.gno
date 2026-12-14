package kitty

import (
	"net/url"
	"strconv"
	"strings"
)

// Render serves the gnoweb pages:
//
//	""                      home: what a kitty is, a free split calculator,
//	                        a form to open a kitty, recent kitties
//	"split?paid=..."        the calculator's result (no transaction needed)
//	"<id>"                  a kitty: who pays whom, balances, charts, forms
//	"<id>/history[/<page>]" the full event log, 100 events per page
//	"<id>/e/<n>"            one event with its shares
//	"<id>/csv[/<page>]"     the log as CSV, for spreadsheets
//	"<id>/cash", "<id>?round=1"  the plan rounded to 0.5 for cash
//	"<id>/receipt/<n>"      a printable receipt for a payment
//	"<id>/m/<member>"       one member's activity and balance over time
//	"<id>/tag/<tag>"        the expenses filed under a #tag
//	"<id>/stats", "<id>/explain", "<id>/summary"  charts, how the plan was
//	                        found, a text summary for a group chat
//	"<id>/whatif?amount=&payer=&split="  the plan if that expense were added
//	"<id>/json", "<id>/badge"  balances and plan as JSON, an SVG status badge
//	"<id>/members", "<id>/search?q=", "<id>/months", "<id>/month/<YYYY-MM>",
//	"<id>/between/<a>/<b>", "<id>/payments", "<id>/comments", "<id>/voids",
//	"<id>/ledger", "<id>/disputes", "<id>/unseen/<member>"  filtered views
//	                        of the log
//	"<id>/settings", "<id>/presets", "<id>/recurring"  settings, saved
//	                        splits, recurring expenses
//	"<id>/pay/<member>"     what one member pays and receives
//	"list[/<page>]", "api"  every listed kitty; the read API
//	"help"                  a cheat sheet
//	"stats"                 numbers across all kitties
//	"find?q=<text>"         kitties whose name contains text
//	"u/<address>[/<page>]"  the kitties an address belongs to, 20 per page
//	"u?addr=<address>"      the same, from the home page's lookup form
func Render(path string) string {
	query := ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path, query = path[:i], path[i+1:]
	}
	path = strings.Trim(path, "/")
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "split":
		return renderSplit(query)
	case path == "find":
		return renderFind(query)
	case path == "stats":
		return renderGlobal()
	case path == "list":
		return renderList(1)
	case len(parts) == 2 && parts[0] == "list":
		p, err := strconv.Atoi(parts[1])
		if err != nil {
			return notFound()
		}
		return renderList(p)
	case path == "api":
		return renderAPI()
	case path == "help":
		return renderHelp()
	case path == "u":
		// The "find your kitties" form on the home page sends u?addr=g1...
		vals, _ := url.ParseQuery(query)
		addr := normAddr(vals.Get("addr"))
		if addr == "" {
			return "# Find your kitties\n\n[Back to Kitty](" + realmLink("") + ")\n\nType your address to list the kitties you are in.\n\n" + userForm("")
		}
		return renderUser(addr, 1)
	case len(parts) == 2 && parts[0] == "u":
		return renderUser(normAddr(parts[1]), 1)
	case len(parts) == 3 && parts[0] == "u":
		p, err := strconv.Atoi(parts[2])
		if err != nil || p < 1 {
			return notFound()
		}
		return renderUser(normAddr(parts[1]), p)
	}
	id, err := strconv.Atoi(parts[0])
	if err != nil {
		return notFound()
	}
	k := getKitty(id)
	if k == nil {
		return "# Kitty not found\n\nThere is no kitty #" + strconv.Itoa(id) + ". [Back to the start](" + realmLink("") + ")\n"
	}
	if len(parts) == 1 {
		if strings.Contains("&"+query+"&", "&round=1&") {
			return renderCash(k)
		}
		return renderKitty(k)
	}
	if len(parts) == 2 {
		switch parts[1] {
		case "cash":
			return renderCash(k)
		case "history":
			return renderHistory(k, 1)
		case "csv":
			return renderCSV(k, 1)
		case "stats":
			return renderStats(k)
		case "explain":
			return renderExplain(k)
		case "whatif":
			return renderWhatIf(k, query)
		case "summary":
			return renderSummary(k)
		case "json":
			return renderJSON(k)
		case "badge":
			return renderBadge(k)
		case "members":
			return renderMembers(k)
		case "search":
			return renderSearch(k, query)
		case "months":
			return renderMonths(k)
		case "payments":
			return renderPayments(k)
		case "comments":
			return renderComments(k)
		case "voids":
			return renderVoids(k)
		case "settings":
			return renderSettings(k)
		case "ledger":
			return renderLedger(k)
		case "disputes":
			return renderDisputes(k)
		case "presets":
			return renderPresets(k)
		case "recurring":
			return renderRecurring(k)
		}
	}
	if len(parts) == 3 {
		switch parts[1] {
		case "history", "csv":
			p, err := strconv.Atoi(parts[2])
			if err != nil || p < 1 {
				return notFound()
			}
			if parts[1] == "csv" {
				return renderCSV(k, p)
			}
			return renderHistory(k, p)
		case "e":
			n, err := strconv.Atoi(parts[2])
			if err != nil || k.event(n) == nil {
				return notFound()
			}
			return renderEvent(k, k.event(n))
		case "receipt":
			n, _ := strconv.Atoi(parts[2])
			return renderReceipt(k, k.event(n))
		case "tag":
			return renderTag(k, parts[2])
		case "m":
			return renderMember(k, k.find(parts[2]))
		case "month":
			return renderMonth(k, parts[2])
		case "unseen":
			return renderUnseen(k, k.find(parts[2]))
		case "pay":
			return renderPay(k, k.find(parts[2]))
		}
	}
	if len(parts) == 4 && parts[1] == "between" {
		return renderBetween(k, k.find(parts[2]), k.find(parts[3]))
	}
	return notFound()
}

func notFound() string {
	return "# Page not found\n\n[Back to the start](" + realmLink("") + ")\n"
}
