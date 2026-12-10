package bricks

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-bobkit001/action/v0"
	"gno.land/p/nym-bobkit001/chart/v0"
	"gno.land/p/nym-bobkit001/ui/v0"
)

const perPage = 20

// activityPerPage shows every stored event on one page: 100 records render
// in about 1.1 billion gas, under half of the 3 billion a page load may use.
const activityPerPage = maxActivity

// Render draws the BRICK pages. Routes: "" (home), "holders", "send",
// "account", "activity" and "plain" (the same data without Bob).
func Render(path string) string {
	req := ui.ParseRequest(ui.RealmURL(pkgPath), path)
	switch req.Route {
	case "":
		return home(req)
	case "holders":
		return holdersPage(req)
	case "send":
		return sendPage(req)
	case "account":
		return accountPage(req)
	case "approve":
		return approvePage(req)
	case "activity":
		return activityPage(req)
	case "plain":
		return plainPage()
	}
	return ui.Page(
		nav(req, ""),
		ui.Empty("search", "Page not found", "There is no BRICK page at "+req.Route+".", ui.Button("Back to BRICK", req.Path(""))),
	)
}

// callGas covers a claim or transfer with room to spare: measured at
// 12M to 22M on gnodev, growing slowly with the number of holders.
const callGas = 50_000_000

func call(fn string, args ...action.Arg) action.Call {
	return action.Call{Pkg: pkgPath, Func: fn, Args: args, Signer: signer, Gas: callGas}
}

func nav(req ui.Request, active string) string {
	return ui.Page(
		ui.Breadcrumb(ui.Crumb{Label: "Bob", Href: "/r/nym-bobkit001/gallery/v0"}, ui.Crumb{Label: "BRICK"}),
		ui.Tabs(req.Path(active),
			ui.Tab{Label: "Overview", Href: req.Path("")},
			ui.Tab{Label: "Holders", Href: req.Path("holders")},
			ui.Tab{Label: "Send", Href: req.Path("send")},
			ui.Tab{Label: "My account", Href: req.Path("account")},
			ui.Tab{Label: "Activity", Href: req.Path("activity")},
		),
	)
}

func home(req ui.Request) string {
	today := dayOf(time.Now().Unix())
	week := lastDays(7)
	weekClaims := 0
	for _, d := range week {
		weekClaims += d.Claims
	}
	return ui.Page(
		nav(req, ""),
		ui.Hero("BRICK",
			"A free test token on gno.land. Claim 100 BRICK every hour, send it to friends, and reload to see this page change. Everything here is drawn by the Bob UI kit, on chain.",
			action.SignButton("Claim 100 BRICK", call("Claim")),
			ui.Button("Send BRICK", req.Path("send"), ui.Outline),
			ui.Button("See this page without Bob", req.Path("plain"), ui.Outline),
		),
		ui.Stats(
			ui.Stat{Label: "Holders", Icon: "users", Value: ui.Number(int64(Holders())), Href: req.Path("holders")},
			ui.Stat{Label: "Supply", Icon: "coins", Value: ui.Compact(float64(TotalSupply()) / float64(unit)), Note: "BRICK claimed so far"},
			ui.Stat{Label: "Claims today", Icon: "gift", Value: ui.Number(int64(today.Claims)), Note: ui.Number(int64(weekClaims)) + " this week"},
			ui.Stat{Label: "Transfers", Icon: "swap", Value: ui.Number(int64(totalTransfers)), Note: ui.Compact(float64(transferVolume)/float64(unit)) + " BRICK moved", Href: req.Path("activity")},
		),
		ui.Section("Claims and transfers", claimsChart(14)),
		ui.Columns(
			ui.Heading(3, "Who holds BRICK")+supplyDonut(),
			ui.Heading(3, "Latest activity")+feed(req, 6)+"\n\n"+ui.Link("All activity", req.Path("activity")),
		),
		ui.Section("Top holders", holdersTable(req, "balance", true, 0, 5), ui.Link("All holders", req.Path("holders"))),
		ui.Section("Who can do what", rulesPanel(),
			ui.Link("See what an address approved", req.Path("account"))),
		ui.Section("How it works",
			ui.Steps(
				ui.Step{Title: "Install Adena", Text: "the gno.land wallet. The signing page adds this network to it for you."},
				ui.Step{Title: "Hold some GNOT", Text: "BRICK is free, but every transaction pays a network fee in GNOT, and the chain locks a deposit for the data it stores: about 1.2 GNOT for your first claim and 0.3 GNOT for later ones. The deposit comes back when that data is deleted."},
				ui.Step{Title: "Press Claim", Text: "the signing page shows the exact call and the fee, then hands it to Adena."},
				ui.Step{Title: "Confirm in Adena, then reload", Text: "100 BRICK lands in your account within a block. Realm pages do not update by themselves."},
			),
			ui.FoldedAlert(ui.Note, "No wallet?", "Every button also has a gnokey command. Open "+action.HelpLink("the Claim function page", call("Claim"))+" to run it from a terminal."),
		),
		footer(),
	)
}

func footer() string {
	return ui.Footer("BRICK is a demo token with no value. Built with " + ui.Link("Bob", "/r/nym-bobkit001/gallery/v0") + ", a UI kit for realm pages. " + ui.Link("Read the code", ui.RealmURL(pkgPath)+"$source") + ".")
}

func lastDays(n int) []Day {
	now := time.Now().Unix()
	out := make([]Day, n)
	for i := 0; i < n; i++ {
		out[i] = dayOf(now - int64(n-1-i)*86400)
	}
	return out
}

func claimsChart(n int) string {
	now := time.Now().Unix()
	labels := make([]string, n)
	claims := make([]float64, n)
	transfers := make([]float64, n)
	for i, d := range lastDays(n) {
		labels[i] = time.Unix(now-int64(n-1-i)*86400, 0).UTC().Format("Jan 2")
		claims[i] = float64(d.Claims)
		transfers[i] = float64(d.Transfers)
	}
	return chart.Bars("Last "+strconv.Itoa(n)+" days", labels, []chart.Series{
		{Name: "Claims", Values: claims},
		{Name: "Transfers", Values: transfers},
	}, chart.Options{Format: chart.Integer})
}

func supplyDonut() string {
	var pts []chart.Point
	rest := TotalSupply()
	byBalance.IterateByOffset(0, 5, func(_ string, v any) bool {
		a := v.(address)
		b := Token.BalanceOf(a)
		pts = append(pts, chart.Point{Label: ui.ShortAddress(a.String()), Value: float64(b) / float64(unit)})
		rest -= b
		return false
	})
	if rest > 0 {
		pts = append(pts, chart.Point{Label: "Everyone else", Value: float64(rest) / float64(unit)})
	}
	return chart.Donut("", pts, chart.Options{Width: 420, Height: 200, Suffix: ""})
}

// holdersTable lists holders in the given order, from offset.
func holdersTable(req ui.Request, sortBy string, desc bool, offset, count int) string {
	var rows [][]string
	add := func(a address) {
		bal := Token.BalanceOf(a)
		share := 0.0
		if ts := TotalSupply(); ts > 0 {
			share = float64(bal) / float64(ts)
		}
		// No rank column: the table also sorts by address, and three
		// columns keep the chips full size on a phone.
		rows = append(rows, []string{
			holderLink(a.String()),
			ui.Amount(bal, Decimals),
			ui.Percent(share, 0),
		})
	}
	switch {
	case sortBy == "address" && !desc:
		holderKeys.IterateByOffset(offset, count, func(k string, _ any) bool { add(address(k)); return false })
	case sortBy == "address":
		holderKeys.ReverseIterateByOffset(offset, count, func(k string, _ any) bool { add(address(k)); return false })
	case !desc:
		byBalance.ReverseIterateByOffset(offset, count, func(_ string, v any) bool { add(v.(address)); return false })
	default:
		byBalance.IterateByOffset(offset, count, func(_ string, v any) bool { add(v.(address)); return false })
	}
	return ui.Table{
		Columns: []ui.Column{
			{Title: "Holder", SortKey: "address"},
			{Title: "Balance", Align: ui.Right, SortKey: "balance"},
			{Title: "Share", Align: ui.Right},
		},
		Rows:   rows,
		Empty:  "Nobody holds BRICK yet. Claim some to be first.",
		SortBy: sortBy,
		Desc:   desc,
		SortLink: func(key string, d bool) string {
			return req.Path("holders", "sort", key, "order", order(d))
		},
	}.String()
}

func order(desc bool) string {
	if desc {
		return "desc"
	}
	return "asc"
}

func holdersPage(req ui.Request) string {
	sortBy := req.Get("sort")
	if sortBy != "address" {
		sortBy = "balance"
	}
	desc := req.Get("order") != "asc"
	if sortBy == "address" && req.Get("order") == "" {
		desc = false
	}
	total := Holders()
	pages := (total + perPage - 1) / perPage
	if pages < 1 {
		pages = 1
	}
	page := req.Int("page", 1, 1, pages)
	return ui.Page(
		nav(req, "holders"),
		ui.Title("Holders", ui.Plural(int64(total), "address holds", "addresses hold")+" BRICK. Click a column to sort."),
		holdersTable(req, sortBy, desc, (page-1)*perPage, perPage),
		ui.Pager(page, pages, func(p int) string {
			return req.Path("holders", "sort", sortBy, "order", order(desc), "page", strconv.Itoa(p))
		}),
		footer(),
	)
}

// sendPage takes a recipient and an amount, then shows the call to sign.
func sendPage(req ui.Request) string {
	to := strings.TrimSpace(req.Get("to"))
	amt := strings.TrimSpace(req.Get("amount"))
	from := strings.TrimSpace(req.Get("from"))
	form := action.Form{Path: "send", Fields: []action.Field{
		action.Input{Name: "to", Label: "Recipient address (g1…)", Value: to, Required: true},
		action.Input{Name: "amount", Label: "Amount of BRICK, e.g. 12.5", Value: amt, Required: true},
		action.Input{Name: "from", Label: "Your address (optional), to preview what changes", Value: from},
	}}.String()
	out := ui.Page(nav(req, "send"), ui.Title("Send BRICK", "Fill in the form, check the call, then sign it with Adena."))
	if to == "" && amt == "" {
		return out + ui.Page(form, footer())
	}
	var problems []string
	if !address(to).IsValid() {
		problems = append(problems, "The recipient is not a valid gno address.")
	}
	base, err := parseAmount(amt)
	if err != "" {
		problems = append(problems, err)
	}
	if from != "" && !address(from).IsValid() {
		problems = append(problems, "Your address is not a valid gno address. Leave it empty to skip the preview.")
	}
	if len(problems) > 0 {
		return out + ui.Page(ui.Alert(ui.Warning, "Check the form", ui.List(problems...)), form, footer())
	}
	c := call("Transfer", action.A("to", to), action.A("amount", strconv.FormatInt(base, 10)))
	return out + ui.Page(
		ui.Alert(ui.Tip, "Ready to sign", "You are sending **"+ui.Text(ui.Amount(base, Decimals))+" BRICK** to "+ui.Code(to)+". The amount is sent in base units: 1 BRICK is 1,000,000."),
		sendChanges(address(from), address(to), base),
		action.Review("Review the transfer", c),
		ui.Details("Change the amount or recipient", form, false),
		footer(),
	)
}

// parseAmount reads a BRICK amount like "12.5" into base units.
func parseAmount(s string) (int64, string) {
	if s == "" {
		return 0, "Enter an amount."
	}
	whole, frac := s, ""
	if i := strings.IndexByte(s, '.'); i >= 0 {
		whole, frac = s[:i], s[i+1:]
	}
	if whole == "" {
		whole = "0"
	}
	if len(frac) > Decimals {
		return 0, "BRICK has at most 6 decimals."
	}
	for len(frac) < Decimals {
		frac += "0"
	}
	w, err1 := strconv.ParseInt(whole, 10, 64)
	f, err2 := strconv.ParseInt(frac, 10, 64)
	if err1 != nil || err2 != nil || w < 0 || f < 0 || strings.ContainsAny(s, "+-") {
		return 0, "The amount must be a positive number, like 12.5."
	}
	if w > 9_000_000_000_000 {
		return 0, "That amount is too large."
	}
	n := w*unit + f
	if n == 0 {
		return 0, "The amount must be more than zero."
	}
	return n, ""
}

func accountPage(req ui.Request) string {
	addr := strings.TrimSpace(req.Get("addr"))
	form := action.Form{Path: "account", Fields: []action.Field{
		action.Input{Name: "addr", Label: "Your address (g1…)", Value: addr, Required: true},
	}}.String()
	out := ui.Page(nav(req, "account"), ui.Title("My account", "Look up any address: its balance, its claims and when it can claim next."))
	if addr == "" {
		return out + ui.Page(form, footer())
	}
	if !address(addr).IsValid() {
		return out + ui.Page(ui.Alert(ui.Warning, "Not an address", "Addresses start with g1 and are 40 characters long."), form, footer())
	}
	a := address(addr)
	bal := Token.BalanceOf(a)
	now := time.Now().Unix()
	next := NextClaim(a)
	var claim string
	if now >= next {
		claim = ui.Status(ui.Success, "Can claim now")
	} else {
		claim = ui.Status(ui.Warning, "Next claim in "+waitText(next-now))
	}
	rank := "none"
	if k := holderKeys.Get(addr); k != nil {
		rank = "#" + ui.Number(int64(rankOf(k.(string))))
	}
	mine := latest(0, 10, func(e Event) bool { return e.To == a || e.From == a })
	return out + ui.Page(
		ui.Identicon(addr, 64),
		ui.Heading(2, ui.ShortAddress(addr)),
		ui.Code(addr),
		ui.Stats(
			ui.Stat{Label: "Balance", Icon: "coins", Value: ui.Amount(bal, Decimals), Note: "BRICK"},
			ui.Stat{Label: "Claims", Icon: "gift", Value: ui.Number(int64(ClaimsOf(a)))},
			ui.Stat{Label: "Rank", Icon: "chart-bar", Value: rank, Note: "of " + ui.Number(int64(Holders()))},
		),
		claim,
		accountActions(req, addr, now >= next),
		ui.Section("Spenders this address approved", spendersPanel(req, a)),
		ui.Section("Recent activity", eventsTable(mine, "No recent activity for this address.")),
		ui.Details("Look up another address", form, false),
		footer(),
	)
}

// rankOf is the position of a byBalance key, 1 for the largest holder.
// It walks every larger holder, so it costs more as holders grow; fine for
// a demo token, but a large token would keep counts in its index instead.
func rankOf(key string) int {
	n := 0
	byBalance.Iterate("", key, func(_ string, _ any) bool { n++; return false })
	return n + 1
}

func activityPage(req ui.Request) string {
	total := activity.Size()
	pages := (total + activityPerPage - 1) / activityPerPage
	if pages < 1 {
		pages = 1
	}
	page := req.Int("page", 1, 1, pages)
	evs := latest((page-1)*activityPerPage, activityPerPage, nil)
	return ui.Page(
		nav(req, "activity"),
		ui.Title("Activity", "The latest "+ui.Plural(int64(total), "claim or transfer", "claims and transfers")+", newest first."),
		eventsTable(evs, "Nothing has happened yet."),
		ui.Pager(page, pages, func(p int) string { return req.Path("activity", "page", strconv.Itoa(p)) }),
		footer(),
	)
}

// holderLink is an address chip linked to its account page here. A link
// inside this realm's own namespace gets no gnoweb link icon, so the chip
// stays clean.
func holderLink(addr string) string {
	return "[" + ui.User(addr, "") + "](" + ui.RealmURL(pkgPath) + ":account?addr=" + addr + ")"
}

func eventsTable(evs []Event, empty string) string {
	if len(evs) == 0 {
		return ui.Paragraph(empty)
	}
	now := time.Now().Unix()
	var recs []ui.Record
	for _, e := range evs {
		amount := ui.Amount(e.Amount, Decimals) + " BRICK"
		to := e.To.String()
		r := ui.Record{
			Summary: ui.ShortAddress(to) + " claimed " + amount,
			Kind:    ui.Success,
			When:    ui.Ago(now - e.Time),
			Fields:  []string{"Type", "Claim from the faucet", "To", holderTextLink(to), "Amount", ui.Text(amount)},
		}
		if e.Kind == "transfer" {
			from := e.From.String()
			r.Summary = ui.ShortAddress(from) + " sent " + amount + " to " + ui.ShortAddress(to)
			r.Kind = ui.Info
			r.Fields = []string{"Type", "Transfer", "From", holderTextLink(from), "To", holderTextLink(to), "Amount", ui.Text(amount)}
		}
		if e.Height > 0 {
			r.Fields = append(r.Fields, "Block", ui.Number(e.Height))
		}
		r.Fields = append(r.Fields, "Event", "#"+strconv.Itoa(e.ID))
		recs = append(recs, r)
	}
	return ui.Records(recs...)
}

// feed is a compact list of the latest events.
func feed(req ui.Request, n int) string {
	evs := latest(0, n, nil)
	if len(evs) == 0 {
		return ui.Paragraph("Nothing yet. Be the first to claim.")
	}
	now := time.Now().Unix()
	var items []string
	for _, e := range evs {
		if e.Kind == "claim" {
			items = append(items, ui.Text(ui.ShortAddress(e.To.String()))+" claimed "+ui.Bold(ui.Amount(e.Amount, Decimals))+" · "+ui.Text(ui.Ago(now-e.Time)))
		} else {
			items = append(items, ui.Text(ui.ShortAddress(e.From.String()))+" sent "+ui.Bold(ui.Amount(e.Amount, Decimals))+" to "+ui.Text(ui.ShortAddress(e.To.String()))+" · "+ui.Text(ui.Ago(now-e.Time)))
		}
	}
	return ui.List(items...)
}

// plainPage is the same information written the way most realms do it
// today, as a point of comparison.
func plainPage() string {
	var b strings.Builder
	b.WriteString("# BRICK\n\n")
	b.WriteString("Name: Brick  \nSymbol: BRICK  \nDecimals: 6  \n")
	b.WriteString("Total supply: " + strconv.FormatInt(TotalSupply(), 10) + "  \n")
	b.WriteString("Holders: " + strconv.Itoa(Holders()) + "  \n")
	b.WriteString("Claims: " + strconv.Itoa(totalClaims) + "  \nTransfers: " + strconv.Itoa(totalTransfers) + "\n\n")
	b.WriteString("To claim, call Claim. To send, call Transfer(to, amount).\n\n")
	b.WriteString("## Holders\n\n")
	byBalance.IterateByOffset(0, 10, func(_ string, v any) bool {
		a := v.(address)
		b.WriteString("- " + a.String() + ": " + strconv.FormatInt(Token.BalanceOf(a), 10) + "\n")
		return false
	})
	b.WriteString("\n[Back to the Bob version](" + ui.RealmURL(pkgPath) + ")\n")
	return b.String()
}

// accountActions offers Claim only when the faucet is open for the account.
func accountActions(req ui.Request, addr string, canClaim bool) string {
	send := ui.Button("Send BRICK", req.Path("send", "from", addr), ui.Outline)
	if !canClaim {
		return ui.Buttons(send)
	}
	return ui.Buttons(action.SignButton("Claim 100 BRICK", call("Claim")), send)
}

// holderTextLink is holderLink without the identicon, for wide tables where
// an image would shrink on a phone.
func holderTextLink(addr string) string {
	return ui.Link(ui.ShortAddress(addr), ui.RealmURL(pkgPath)+":account?addr="+addr)
}

// rulesPanel lists the realm's powers, including the ones nobody has.
func rulesPanel() string {
	sig := ui.Italic("gnoweb's own function pages")
	if signer != "" {
		sig = ui.Code(signer)
	}
	return ui.Permissions(
		ui.Permission{Who: holderTextLink(owner.Owner().String()), Can: "Change the signing page the buttons open", Limit: "now " + sig, Kind: ui.Warning},
		ui.Permission{Can: "Claim 100 BRICK", Limit: "once an hour per address", Kind: ui.Info},
		ui.Permission{Who: "Any holder", Can: "Send or approve their own BRICK", Limit: "up to their balance", Kind: ui.Info},
		ui.Permission{Who: "Approved spenders", Can: "Move a holder's BRICK with TransferFrom", Limit: "up to the approved amount, until revoked", Kind: ui.Info},
		ui.Permission{Who: ui.Italic("Nobody"), Can: "Mint outside claims, freeze accounts or take BRICK back", Limit: "not in the code", Kind: ui.Success},
	)
}

// spendersPanel lists who o approved, with a link to change or revoke each.
func spendersPanel(req ui.Request, o address) string {
	var perms []ui.Permission
	for _, sp := range SpendersOf(o) {
		left := Token.Allowance(o, sp)
		revoke := call("Approve", action.A("spender", sp.String()), action.A("amount", "0"))
		change := req.Path("approve", "spender", sp.String(), "amount", ui.Decimal(float64(left)/float64(unit), Decimals), "from", o.String())
		perms = append(perms, ui.Permission{
			Who:    holderTextLink(sp.String()),
			Can:    "Move this address's BRICK",
			Limit:  ui.Text(ui.Amount(left, Decimals)) + " BRICK left",
			Action: ui.Link("Change", change) + " · " + ui.Link("Revoke", revoke.SignURL()),
			Kind:   ui.Warning,
		})
	}
	add := ui.Buttons(ui.Button("Approve a spender", req.Path("approve", "from", o.String()), ui.Outline))
	if len(perms) == 0 {
		return ui.Paragraph("No spenders approved. Nobody else can move this address's BRICK.") + add
	}
	return ui.Permissions(perms...) + add
}

func approvePage(req ui.Request) string {
	sp := strings.TrimSpace(req.Get("spender"))
	amt := strings.TrimSpace(req.Get("amount"))
	from := strings.TrimSpace(req.Get("from"))
	form := action.Form{Path: "approve", Fields: []action.Field{
		action.Input{Name: "spender", Label: "Spender address (g1…), a person or a realm", Value: sp, Required: true},
		action.Input{Name: "amount", Label: "Most they may move, in BRICK (0 revokes)", Value: amt, Required: true},
		action.Input{Name: "from", Label: "Your address (optional), to preview what changes", Value: from},
	}}.String()
	out := ui.Page(nav(req, "account"), ui.Title("Approve a spender", "Let another address or a realm move some of your BRICK, up to a limit. You can change or revoke it any time."))
	if sp == "" && amt == "" {
		return out + ui.Page(
			ui.Alert(ui.Warning, "Only approve addresses you trust", "A spender can move up to the amount you set, to anyone, without asking again."),
			form, footer())
	}
	var problems []string
	if !address(sp).IsValid() {
		problems = append(problems, "The spender is not a valid gno address.")
	}
	base, err := int64(0), ""
	if amt != "0" {
		base, err = parseAmount(amt)
	}
	if err != "" {
		problems = append(problems, err)
	}
	if from != "" && !address(from).IsValid() {
		problems = append(problems, "Your address is not a valid gno address. Leave it empty to skip the preview.")
	}
	if len(problems) > 0 {
		return out + ui.Page(ui.Alert(ui.Warning, "Check the form", ui.List(problems...)), form, footer())
	}
	c := call("Approve", action.A("spender", sp), action.A("amount", strconv.FormatInt(base, 10)))
	what := "You are letting " + ui.Code(sp) + " move up to **" + ui.Text(ui.Amount(base, Decimals)) + " BRICK** of yours. This replaces any earlier limit for them."
	if base == 0 {
		what = "You are revoking " + ui.Code(sp) + ". They will not be able to move any of your BRICK."
	}
	return out + ui.Page(
		ui.Alert(ui.Tip, "Ready to sign", what),
		approveChanges(address(from), address(sp), base),
		action.Review("Review the approval", c),
		ui.Details("Change the spender or amount", form, false),
		footer(),
	)
}

func brick(v int64) string { return ui.Amount(v, Decimals) + " BRICK" }

// sendChanges previews both balances, read from the chain now. Without the
// sender's address it says how to get the preview.
func sendChanges(from, to address, amount int64) string {
	if from == "" {
		return ui.Paragraph("Add your address to the form to see both balances before and after.")
	}
	fb, tb := Token.BalanceOf(from), Token.BalanceOf(to)
	if amount > fb {
		return ui.Alert(ui.Caution, "Not enough BRICK", "That address holds "+ui.Text(brick(fb))+". The transaction would fail and still cost the fee.")
	}
	if from == to {
		return ui.Paragraph("You are sending to yourself: no balance changes.")
	}
	return ui.Heading(3, "What changes") + ui.Changes(
		ui.Change{Field: "Your balance", Before: brick(fb), After: brick(fb - amount)},
		ui.Change{Field: "Balance of " + ui.ShortAddress(to.String()), Before: brick(tb), After: brick(tb + amount)},
	)
}

// approveChanges previews the allowance before and after.
func approveChanges(o, spender address, amount int64) string {
	if o == "" {
		return ui.Paragraph("Add your address to the form to see the allowance before and after.")
	}
	cur := Token.Allowance(o, spender)
	if cur == amount {
		return ui.Paragraph("Nothing changes: " + ui.Text(ui.ShortAddress(spender.String())) + " may already move " + ui.Text(brick(cur)) + ".")
	}
	b, a := "", ""
	if cur > 0 {
		b = brick(cur)
	}
	if amount > 0 {
		a = brick(amount)
	}
	out := ui.Heading(3, "What changes") + ui.Changes(ui.Change{Field: "What " + ui.ShortAddress(spender.String()) + " may move", Before: b, After: a})
	if amount > 0 && !approvals.Has(o.String()+"/"+spender.String()) && len(SpendersOf(o)) >= maxSpenders {
		out += ui.Alert(ui.Caution, "Too many spenders", "That address already has 20 spenders approved. Revoke one first, or this transaction fails.")
	}
	return out
}
