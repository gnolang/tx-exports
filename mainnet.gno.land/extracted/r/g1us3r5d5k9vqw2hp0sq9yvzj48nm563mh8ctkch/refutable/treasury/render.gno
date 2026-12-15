package treasury

import (
	"chain/runtime"
	"net/url"
	"strconv"
	"strings"

	rf "gno.land/p/g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch/refutable"
	"gno.land/p/moul/txlink/v0"
)

const (
	pkgFull = "gno.land/r/g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch/refutable/treasury"
	pkgWeb  = "/r/g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch/refutable/treasury"
	frameP  = "/p/g1us3r5d5k9vqw2hp0sq9yvzj48nm563mh8ctkch/refutable"
	simBase = pkgWeb + ":sim?"
	listURL = pkgWeb + ":counterexamples"
	mapURL  = pkgWeb + ":map"
	repoURL = "https://github.com/Haseo97/Refutable"

	colorYou    = "#2563eb"
	colorAuthor = "#9ca3af"
)

// Render serves the paper. Routes:
//
//	""                 the paper at the author's parameters
//	"sim?k=v&..."      the paper recomputed at the reader's parameters
//	"map?k=v&..."      live sensitivity map around a parameter set
//	"counterexamples"  every verified counter-example
func Render(path string) string {
	route, query := path, ""
	if i := strings.Index(path, "?"); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	switch strings.Trim(route, "/") {
	case "":
		return renderHome()
	case "sim":
		return renderSim(query)
	case "map":
		return renderMap(query)
	case "counterexamples":
		return renderList(query)
	}
	return "# Not found\n\n[Back to the paper](" + pkgWeb + ")\n"
}

func header(sb *strings.Builder) {
	sb.WriteString(rf.Banner(book, model, simBase, listURL))
}

func nav() string {
	return "[Paper](" + pkgWeb + ") · [Stress-test](" + simBase + ") · [Sensitivity map](" + mapURL + ") · [Counter-examples (" +
		itoa(book.Size()) + ")](" + listURL + ") · [Model code](" + pkgWeb + "$source&file=model.gno) · [Framework](" + frameP + ") · [GitHub](" + repoURL + ")\n\n"
}

func renderHome() string {
	var sb strings.Builder
	header(&sb)
	p := rf.Defaults(specs)
	r, vs := rf.Evaluate(model, p)

	sb.WriteString("# Can a community treasury survive 36 months?\n\n")
	sb.WriteString("*A refutable paper: every number below is computed live by [this realm's code](" + pkgWeb + "$source&file=model.gno). " +
		"Change the assumptions in the URL. If you find assumptions inside the declared domain that break a claim, submit them: " +
		"the realm re-runs the model and pins your counter-example to the top of this page, permanently.*\n\n")
	sb.WriteString(nav())

	sb.WriteString("## Abstract\n\n")
	sb.WriteString("A protocol treasury holds 40M of its own tokens, worth $10.0M at $0.25. It pays a fixed dollar grant budget every month by selling tokens, " +
		"and earns a fee on the volume its users generate. Users grow and churn, emissions dilute the token, and the price follows user growth. " +
		"We claim that, for **every** combination of assumptions in the declared domain, the treasury keeps a 36-month runway (C1), " +
		"never loses 80% of its value in year 1 (C2) and is self-sustaining by month 24 (C3).\n\n")

	sb.WriteString("## Claims\n\n")
	sb.WriteString(claimsTable(vs, nil))

	sb.WriteString("## Results at the author's assumptions\n\n")
	sb.WriteString(valueChart(r, nil, 0) + "\n\n")
	sb.WriteString(flowChart(r, nil) + "\n\n")
	sb.WriteString(rf.SeriesTable(r, []string{"value", "price", "users", "fees", "grants"}, 6) + "\n")

	sb.WriteString("## The model\n\n")
	sb.WriteString("Month by month, with integer fixed-point math (USD in whole dollars, price in micro-dollars, rates in basis points):\n\n")
	sb.WriteString("```\nnetGrowth = growth - churn\nusers     = min(users × (1 + netGrowth), 5,000,000)\nfees      = users × $2,000 volume × fee\n" +
		"priceMove = elasticity/10 × netGrowth − inflation/12\nprice     = price × (1 + priceMove)\ntokens   += (fees − grants) / price\n```\n\n")
	sb.WriteString("The run stops in the month the treasury cannot pay its grants. Fixed starting point: 40,000,000 tokens at $0.25, 20,000 users, " +
		"$2,000 of volume per user per month, a market of at most 5,000,000 users, 48 simulated months. " +
		"Every multiplication is overflow-checked; the same parameters always give the same result, on any node.\n\n")

	sb.WriteString("## Assumptions and declared domain\n\n")
	sb.WriteString("The author asserts the claims for **every** value inside these ranges. That is what makes them refutable.\n\n")
	sb.WriteString(rf.ParamsTable(p, false) + "\n")

	sb.WriteString("## Stress-test it\n\n")
	sb.WriteString("Append parameters to the URL, for example `" + pkgWeb + ":sim?churn=8&inflation=20`. Missing keys keep the author's value. Some starting points:\n\n")
	for _, ex := range examples {
		q, _ := rf.ParseStrict(specs, ex.q)
		_, v := rf.Evaluate(model, q)
		sb.WriteString("- [" + ex.name + "](" + simBase + ex.q + ") `" + ex.q + "`: " + summary(v) + "\n")
	}
	sb.WriteString("\nOr open the [sensitivity map](" + mapURL + "): the realm sweeps each parameter across its whole domain and colors every cell by which claims survive.\n\n")
	if n := book.CountFor("C2"); n == 0 {
		sb.WriteString("> **Open problem:** C2 is unbroken. No single parameter breaks it on its own: it takes a combination. Be the first.\n\n")
	} else if first, ok := book.FirstFor("C2"); ok {
		sb.WriteString("> **Solved problem:** C2 resisted every single-parameter change, but a combination broke it: [`" + first.Changed + "`](" + simBase + first.Changed +
			"), found by `" + first.Submitter.String() + "` (" + rf.Plural(n, "counter-example") + " so far).\n\n")
	}

	sb.WriteString("## Submit a counter-example\n\n")
	sb.WriteString("When a stress-test breaks a claim, the page gives you a ready-made transaction. `SubmitCounterExample(claimID, params)` re-runs the model on chain, " +
		"rejects parameters outside the domain, rejects claims that actually hold and rejects duplicates. If the claim really fails, the counter-example is stored forever with your address, " +
		"and the warning above the title appears for every reader. The author can append a response, never delete.\n\n")
	sb.WriteString("[All counter-examples](" + listURL + ")\n")
	return sb.String()
}

type example struct{ name, q string }

var examples = []example{
	{"Faster growth", "growth=10"},
	{"Cheaper fees", "fee=10"},
	{"Runaway emissions", "inflation=40"},
	{"Bear market", "churn=10&grants=250"},
	{"Everything goes wrong at once", "growth=2&churn=9&inflation=30&grants=300"},
}

func summary(vs []rf.Verdict) string {
	var broken []string
	for i, c := range model.Claims() {
		if !vs[i].Holds {
			broken = append(broken, c.ID)
		}
	}
	if len(broken) == 0 {
		return "all claims hold ✅"
	}
	return "breaks " + strings.Join(broken, ", ") + " ❌"
}

// claimsTable renders claim verdicts; mine (optional) adds a column for the
// reader's parameters next to the author's defaults.
func claimsTable(def []rf.Verdict, mine []rf.Verdict) string {
	var sb strings.Builder
	if mine == nil {
		sb.WriteString("| | Claim | At author's assumptions | On-chain counter-examples |\n|---|---|---|---|\n")
	} else {
		sb.WriteString("| | Claim | Author's assumptions | **Your assumptions** |\n|---|---|---|---|\n")
	}
	for i, c := range model.Claims() {
		row := "| **" + c.ID + "** | **" + c.Title + "**: " + c.Statement + " | " + rf.Badge(def[i], "month") + "<br>" + rf.PlainText(def[i].Detail) + " | "
		if mine == nil {
			n := book.CountFor(c.ID)
			if n == 0 {
				row += "none yet"
			} else {
				row += "**" + itoa(n) + "** ([see](" + listURL + "))"
			}
		} else {
			row += rf.Badge(mine[i], "month") + "<br>" + rf.PlainText(mine[i].Detail)
		}
		sb.WriteString(row + " |\n")
	}
	return sb.String() + "\n"
}

func valueChart(r rf.Result, def *rf.Result, mark int) string {
	c := rf.Chart{
		Title: "Treasury value (USD)", StepName: "month", Scale: 1,
		HasThreshold: true, Threshold: StartValue / 5, ThresholdLabel: "C2 floor: 20% of start",
	}
	if def != nil {
		c.Lines = append(c.Lines, rf.Line{Label: "author", Values: def.Values("value"), Color: colorAuthor, Dashed: true})
		c.Lines = append(c.Lines, rf.Line{Label: "you", Values: r.Values("value"), Color: colorYou})
	} else {
		c.Lines = append(c.Lines, rf.Line{Label: "treasury", Values: r.Values("value"), Color: colorYou})
	}
	if r.Halted > 0 {
		c.MarkStep, c.MarkLabel = r.Halted, "empty in month "+itoa(r.Halted)
	} else if mark > 0 {
		c.MarkStep, c.MarkLabel = mark, "claim fails"
	}
	return c.Markdown()
}

func flowChart(r rf.Result, def *rf.Result) string {
	c := rf.Chart{Title: "Monthly fees vs grants (USD)", StepName: "month", Scale: 1, MarkStep: 24, MarkLabel: "C3: month 24"}
	if def != nil {
		c.Lines = append(c.Lines, rf.Line{Label: "author fees", Values: def.Values("fees"), Color: colorAuthor, Dashed: true})
	}
	c.Lines = append(c.Lines, rf.Line{Label: "grants", Values: r.Values("grants"), Color: "#dc2626"})
	c.Lines = append(c.Lines, rf.Line{Label: "fees", Values: r.Values("fees"), Color: "#16a34a"})
	return c.Markdown()
}

func renderSim(query string) string {
	var sb strings.Builder
	header(&sb)
	p, warns := rf.ParseLenient(specs, query)
	def := rf.Defaults(specs)
	rd, vd := rf.Evaluate(model, def)
	r, v := rf.Evaluate(model, p)

	changed := p.EncodeChanged()
	if changed == "" {
		sb.WriteString("# Stress-test: author's assumptions\n\n")
	} else {
		sb.WriteString("# Stress-test: `" + changed + "`\n\n")
	}
	sb.WriteString(nav())
	for _, w := range warns {
		sb.WriteString("> ⚠️ " + w + "\n>\n")
	}
	if len(warns) > 0 {
		sb.WriteString("\n")
	}

	sb.WriteString("## Verdict\n\n")
	sb.WriteString(claimsTable(vd, v))
	sb.WriteString(submitSection(p, v))

	sb.WriteString("## What changed\n\n")
	sb.WriteString(diffTable(rd, r))
	sb.WriteString(valueChart(r, &rd, firstFail(v)) + "\n\n")
	sb.WriteString(flowChart(r, &rd) + "\n\n")

	sb.WriteString("## Turn the knobs\n\n")
	sb.WriteString(knobs(p))
	sb.WriteString("\n[Sensitivity map around these assumptions](" + pkgWeb + ":map?" + changed + ") · [Reset](" + simBase + ")\n\n")

	sb.WriteString("## Month by month\n\n")
	sb.WriteString(rf.SeriesTable(r, []string{"value", "tokens", "price", "users", "fees"}, 3) + "\n")
	return sb.String()
}

func firstFail(vs []rf.Verdict) int {
	for _, v := range vs {
		if !v.Holds && v.Step > 0 {
			return v.Step
		}
	}
	return 0
}

func submitSection(p rf.Params, vs []rf.Verdict) string {
	var sb strings.Builder
	for i, c := range model.Claims() {
		if vs[i].Holds {
			continue
		}
		if idx, ok := book.Find(c.ID, p.Encode()); ok {
			sb.WriteString(rf.Alert("NOTE", "Claim "+c.ID+" breaks here, and this counter-example is already on chain",
				"Recorded as [#"+itoa(idx)+"]("+listURL+"). Try a different combination to add your own."))
			continue
		}
		args := p.EncodeChanged()
		link := txlink.NewLink("SubmitCounterExample").AddArgs("claimID", c.ID, "params", args).URL()
		body := "You found assumptions inside the declared domain where **" + c.ID + " (" + c.Title + ")** fails: " + rf.PlainText(vs[i].Detail) + ".\n\n" +
			"[Submit it with your wallet](" + link + "), or with gnokey:\n\n" +
			"```\n" + gnokeyCmd(c.ID, args) + "\n```\n\n" +
			"Want proof first? This free read-only query runs the same check the transaction will:\n\n" +
			"```\n" + qevalCmd(c.ID, args) + "\n```\n\n" +
			"The realm will re-run the model, verify the failure and pin your counter-example to the top of the paper. " +
			"Storing it locks a storage deposit of roughly 0.4 to 1 GNOT from your account (most for a claim's first counter-example)."
		sb.WriteString(rf.Alert("TIP", "Counter-example found for "+c.ID, body))
	}
	return sb.String()
}

// rpcRemote is the public RPC for the chain this realm runs on.
func rpcRemote() string {
	switch runtime.ChainID() {
	case "gnoland-1":
		return "https://rpc.gno.land:443"
	case "onyx-1":
		return "https://rpc.onyx.testnets.gno.land:443"
	}
	return "http://127.0.0.1:26657"
}

func gnokeyCmd(claimID, args string) string {
	return "gnokey maketx call -pkgpath \"" + pkgFull + "\" \\\n" +
		"  -func SubmitCounterExample -args \"" + claimID + "\" -args \"" + args + "\" \\\n" +
		"  -gas-fee 100000ugnot -gas-wanted 40000000 -broadcast \\\n" +
		"  -chainid " + runtime.ChainID() + " -remote " + rpcRemote() + " YOUR_KEY"
}

func qevalCmd(claimID, args string) string {
	return "gnokey query vm/qeval -remote " + rpcRemote() + " \\\n" +
		"  -data '" + pkgFull + ".Check(\"" + claimID + "\",\"" + args + "\")'"
}

func diffTable(def, r rf.Result) string {
	row := func(name string, a, b string) string { return "| " + name + " | " + a + " | **" + b + "** |\n" }
	var sb strings.Builder
	sb.WriteString("| Metric | Author's assumptions | Yours |\n|---|---:|---:|\n")
	sb.WriteString(row("Runway", runway(def), runway(r)))
	sb.WriteString(row("Year-1 low", pctOfStart(minFirst(def.Values("value"), 12)), pctOfStart(minFirst(r.Values("value"), 12))))
	sb.WriteString(row("Treasury value, month 36", usdAt(def, "value", 36), usdAt(r, "value", 36)))
	sb.WriteString(row("Users, month 36", numAt(def, "users", 36), numAt(r, "users", 36)))
	sb.WriteString(row("Token price, month 36", priceAt(def, 36), priceAt(r, 36)))
	sb.WriteString(row("Fees, month 24", usdAt(def, "fees", 24), usdAt(r, "fees", 24)))
	return sb.String() + "\n"
}

func runway(r rf.Result) string {
	if r.Halted > 0 {
		return itoa(r.Halted-1) + " months"
	}
	return "> " + itoa(Horizon) + " months"
}

func minFirst(v []int64, n int) int64 {
	if len(v) < n {
		return 0
	}
	low := v[0]
	for i := 1; i < n; i++ {
		if v[i] < low {
			low = v[i]
		}
	}
	return low
}

func pctOfStart(v int64) string { return itoa(int(v*100/StartValue)) + "% of start" }

func usdAt(r rf.Result, key string, month int) string {
	v := r.Values(key)
	if len(v) < month {
		return "empty"
	}
	return "$" + rf.FormatFixed(v[month-1], 1, 0)
}

func numAt(r rf.Result, key string, month int) string {
	v := r.Values(key)
	if len(v) < month {
		return "—"
	}
	return rf.FormatFixed(v[month-1], 1, 0)
}

func priceAt(r rf.Result, month int) string {
	v := r.Values("price")
	if len(v) < month {
		return "—"
	}
	return "$" + rf.FormatFixed(v[month-1], price6, 3)
}

// knobs renders one row per parameter with links that nudge it.
func knobs(p rf.Params) string {
	var sb strings.Builder
	sb.WriteString("| Parameter | Value | Nudge |\n|---|---:|---|\n")
	for i, s := range specs {
		var links []string
		for _, k := range []int64{-5, -1, 1, 5} {
			v := rf.Clamp(p.At(i)+k*s.Step, s.Min, s.Max)
			if v == p.At(i) {
				continue
			}
			label := "+" + rf.FormatFixed(k*s.Step, 1, 0)
			if k < 0 {
				label = "−" + rf.FormatFixed(-k*s.Step, 1, 0)
			}
			links = append(links, "["+label+"]("+simBase+p.With(s.Key, v).EncodeChanged()+")")
		}
		val := rf.FormatFixed(p.At(i), 1, 0) + " " + s.Unit
		if !p.IsDefault(i) {
			val = "**" + val + "**"
		}
		sb.WriteString("| " + s.Label + " | " + val + " | " + strings.Join(links, " ") + " |\n")
	}
	return sb.String()
}

// renderMap sweeps each parameter over its whole domain, holding the others
// at the given point, and colors each cell by the claims that survive.
func renderMap(query string) string {
	var sb strings.Builder
	header(&sb)
	p, warns := rf.ParseLenient(specs, query)
	sb.WriteString("# Sensitivity map\n\n")
	sb.WriteString(nav())
	for _, w := range warns {
		sb.WriteString("> ⚠️ " + w + "\n>\n")
	}
	center := p.EncodeChanged()
	if center == "" {
		center = "the author's assumptions"
	} else {
		center = "`" + center + "`"
	}
	sb.WriteString("Each row moves one parameter across its declared domain while the others stay at " + center +
		". Every cell is a full simulation, computed now by the realm. Click a cell to open it.\n\n")
	sb.WriteString("🟩 all claims hold · 🟥 C1 broken · 🟪 C2 broken · 🟧 only C3 broken · ⬜ current value\n\n")
	sb.WriteString("| Parameter | Domain | Low → high |\n|---|---|---|\n")
	c2Seen := false
	for i, s := range specs {
		var cells strings.Builder
		for v := s.Min; v <= s.Max; v += s.Step {
			q := p.With(s.Key, v)
			_, vs := rf.Evaluate(model, q)
			cell := "🟩"
			switch {
			case !vs[0].Holds:
				cell = "🟥"
			case !vs[1].Holds:
				cell = "🟪"
			case !vs[2].Holds:
				cell = "🟧"
			}
			if !vs[1].Holds {
				c2Seen = true
			}
			if v == p.At(i) {
				cell = "⬜"
			}
			cells.WriteString("[" + cell + "](" + simBase + q.EncodeChanged() + ")")
		}
		sb.WriteString("| " + s.Label + " (`" + s.Key + "`) | " + rf.FormatFixed(s.Min, 1, 0) + "–" + rf.FormatFixed(s.Max, 1, 0) + " " + s.Unit + " | " + cells.String() + " |\n")
	}
	if c2Seen {
		sb.WriteString("\nC2 breaks somewhere on this map (a red cell may hide it: C1 is shown first). Open a cell to check.\n")
	} else {
		sb.WriteString("\nNo single move from this point breaks C2. Move the center: add parameters to this page's URL, e.g. [`:map?churn=10&grants=300`](" + mapURL + "?churn=10&grants=300).\n")
	}
	return sb.String()
}

func renderList(query string) string {
	page := 1
	if len(query) <= rf.MaxQueryLen {
		if q, err := url.ParseQuery(query); err == nil {
			if n, err := strconv.Atoi(q.Get("page")); err == nil {
				page = n
			}
		}
	}
	var sb strings.Builder
	header(&sb)
	sb.WriteString("# Counter-examples\n\n")
	sb.WriteString(nav())
	sb.WriteString("Every entry was verified by the realm when it was submitted: the model was re-run with these parameters and the claim failed. " +
		"Entries are append-only. The author (`" + Author.String() + "`) may add a response under an entry, never edit or remove it.\n\n")
	sb.WriteString(rf.CounterExampleList(book, "month", simBase, listURL, page))
	return sb.String()
}
