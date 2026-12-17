package gallery

import (
	"strconv"
	"time"

	"gno.land/p/nym-bobkit001/action/v1"
	"gno.land/p/nym-bobkit001/chart/v0"
	"gno.land/p/nym-bobkit001/ui/v1"
)

// Example pages: whole realm pages built only from Bob, with made-up data,
// to show what the parts add up to. Each says plainly that its numbers are
// examples and points to BRICK for a live one.

type examplePage struct {
	slug, title, icon, intro string
	render                   func(req ui.Request) string
}

func examplePages() []examplePage {
	return []examplePage{
		{slug: "token", title: "Token dashboard", icon: "coins", intro: "Holders, transfers by hour, a year of activity, top holders and recent events.", render: tokenExample},
		{slug: "dao", title: "DAO", icon: "users", intro: "Treasury, a proposal with its vote and what it changes, members and a governance timeline.", render: daoExample},
		{slug: "govdao", title: "GovDAO, live", icon: "users", intro: "The real GovDAO proposals and validator set of the chain this runs on, with vote buttons that call GovDAO.", render: govdaoExample},
		{slug: "bounties", title: "Bounty board", icon: "briefcase", intro: "Open, claimed and paid bounties on a board, payouts as records, and where the budget went.", render: bountyExample},
		{slug: "status", title: "Network status", icon: "chart-line", intro: "Validators, uptime, block times and incidents, the way a status page reads.", render: statusExample},
	}
}

func examplesPage(req ui.Request, slug string) string {
	pages := examplePages()
	if slug == "" {
		var cards []ui.Card
		for _, p := range pages {
			cards = append(cards, ui.Card{Icon: p.icon, Title: p.title, Href: req.Path("examples/" + p.slug), Action: "View page", Body: ui.Text(p.intro)})
		}
		return ui.Page(
			nav(req, "examples"),
			ui.Title("Examples", "Whole realm pages built only from Bob. Open one, then open its Source tab: each is a single Render function."),
			ui.Cards(3, cards...),
			footer(),
		)
	}
	for _, p := range pages {
		if p.slug == slug {
			var tabs []ui.Tab
			for _, o := range pages {
				tabs = append(tabs, ui.Tab{Label: o.title, Href: req.Path("examples/" + o.slug)})
			}
			return ui.Page(
				nav(req, "examples"),
				ui.Tabs(req.Path("examples/"+p.slug), tabs...),
				p.render(req),
				aboutExample(p.slug),
				footer(),
			)
		}
	}
	return ui.Page(nav(req, "examples"), ui.Empty("search", "No such example", "There is no example called "+slug+".", ui.Button("All examples", req.Path("examples"))))
}

// wave makes a repeatable wavy series: n values around base, drifting by
// trend per step. A small LCG keeps it the same on every render.
func wave(seed uint32, n int, base, spread, trend float64) []float64 {
	out := make([]float64, n)
	s := seed
	for i := range out {
		s = s*1664525 + 1013904223
		noise := float64(s>>8)/float64(1<<24) - 0.5
		v := base + trend*float64(i) + noise*spread
		if v < 0 {
			v = 0
		}
		out[i] = float64(int64(v))
	}
	return out
}

func dayLabels(end time.Time, n int) []string {
	out := make([]string, n)
	for i := range out {
		out[i] = end.AddDate(0, 0, i-n+1).Format("Jan 2")
	}
	return out
}

// exampleEnd is the last day of the example data, fixed so the pages do
// not change with the clock.
var exampleEnd = time.Date(2026, 12, 9, 0, 0, 0, 0, time.UTC)

var exampleAddrs = []string{
	"g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5",
	"g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj",
	"g1manfred47kzduec920z88wfr64ylksmdcedlf5",
	"g1kcdd3n0d472g2p5l8svyg9t0wq6h5857nq992f",
	"g1d598tyfatprdstalqutk62cnzpm3thvyy9mypg",
	"g1w4qqmxdk59xsh3x5hnp2z78s4ymyva8pnenfem",
	"g14supzhx0v5sza947sdh4x74wnws9xvcfwdecef",
}

func tokenExample(req ui.Request) string {
	holders := wave(7, 30, 820, 30, 14)
	days := dayLabels(exampleEnd, 30)

	// Transfers by weekday and hour: busier on weekday afternoons.
	weekdays := []string{"Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"}
	hours := make([]string, 24)
	heat := make([][]float64, 7)
	for d := range heat {
		heat[d] = make([]float64, 24)
		noise := wave(uint32(d+11), 24, 0, 6, 0)
		for h := range heat[d] {
			hours[h] = strconv.Itoa(h) + "h"
			v := 4.0
			if h >= 9 && h <= 22 {
				v += 10
			}
			if h >= 14 && h <= 19 {
				v += 12
			}
			if d >= 5 {
				v *= 0.6
			}
			heat[d][h] = v + noise[h]
		}
	}
	year := wave(3, 365, 6, 14, 0.06)
	for i := range year {
		if i%9 == 4 || i < 40 && i%3 != 0 {
			year[i] = 0
		}
	}

	var board []ui.Entry
	scores := []float64{412_000, 238_500, 120_400, 96_000, 41_250}
	names := []string{"treasury", "alice", "", "bob", ""}
	for i, sc := range scores {
		board = append(board, ui.Entry{Addr: exampleAddrs[i], Name: names[i], Value: ui.Number(int64(sc)) + " ACRN", Score: sc})
	}

	return ui.Page(
		ui.Hero("Acorn",
			"A community token for a fictional garden club. Members earn ACRN for showing up and spend it on seeds.",
			action.SignButton("Try a real claim with BRICK", demoCall("Claim")),
			ui.Button("Holders", "#top-holders", ui.Outline),
		),
		ui.Badges(ui.BP("supply", "1M ACRN", ui.Info), ui.BP("holders", "1,231", ui.Success), ui.B("GRC20", ui.Note)),
		ui.Stats(
			ui.Stat{Label: "Holders", Icon: "users", Value: "1,231", Delta: "+48", Trend: ui.Up, Note: "last 30 days"},
			ui.Stat{Label: "Transfers today", Icon: "send", Value: "312", Delta: "+9%", Trend: ui.Up},
			ui.Stat{Label: "Supply", Icon: "coins", Value: "1M", Note: "fixed, all minted"},
			ui.Stat{Label: "Active wallets", Icon: "wallet", Value: "204", Delta: "-3%", Trend: ui.Down, Note: "this week"},
		),
		ui.Section("Holders over time",
			chart.Line("Holders, last 30 days", days, []chart.Series{{Name: "Holders", Values: holders}}, chart.Options{Area: true, Format: chart.Integer}),
		),
		ui.Section("When people trade",
			chart.Heatmap("Transfers by weekday and hour (UTC)", weekdays, hours, heat, chart.Options{Format: chart.Integer}),
		),
		ui.Section("A year of activity",
			chart.Calendar("Transfers per day", exampleEnd.AddDate(0, 0, -364), year, chart.Options{Format: chart.Integer}),
		),
		ui.Section("Who holds ACRN",
			ui.Columns(
				chart.Donut("Supply by holder", []chart.Point{{"treasury", 412_000}, {"alice", 238_500}, {"g1manf…edlf5", 120_400}, {"bob", 96_000}, {"1,227 others", 133_100}}, chart.Options{Width: 440}),
				ui.Heading(3, "Concentration")+
					ui.Progress(41.2, 100, "Held by the treasury", 0)+"\n\n"+
					ui.Progress(90.8, 100, "Held by the top 5", 0)+"\n\n"+
					ui.Paragraph("The treasury pays out member rewards each week, so its share falls over time."),
			),
		),
		ui.Section("Top holders", ui.Leaderboard(board...)),
		ui.Section("Recent events", ui.Timeline(
			ui.Event{Title: "Weekly rewards paid", When: "Dec 8", Text: "4,200 ACRN to 61 members.", Kind: ui.Success},
			ui.Event{Title: "Seed shop opened", When: "Dec 5", Text: "Members can spend ACRN on seed packs.", Kind: ui.Tip, Icon: "gift"},
			ui.Event{Title: "Large transfer", When: "Dec 2", Text: "50,000 ACRN from the treasury to a multisig.", Kind: ui.Warning},
			ui.Event{Title: "Token launched", When: "Sep 14", Text: "1,000,000 ACRN minted to the treasury.", Kind: ui.Info, Icon: "rocket"},
		)),
	)
}

func daoExample(req ui.Request) string {
	voted := ""
	if v := req.Get("vote"); v == "yes" || v == "no" || v == "abstain" {
		c := action.Call{Pkg: "gno.land/r/example/garden/dao", Func: "Vote", Args: []action.Arg{action.A("id", "12"), action.A("choice", v)}}
		voted = ui.Alert(ui.Tip, "In a real DAO, this button opens Adena",
			"With the call below, for you to check and approve. This example has no DAO behind it, so nothing is sent.\n\n"+
				ui.CodeBlock("bash", c.Command("mykey")))
	}
	if req.Get("delegate") == "alice" {
		c := action.Call{Pkg: "gno.land/r/example/garden/dao", Func: "Delegate", Args: []action.Arg{action.A("to", exampleAddrs[0])}}
		voted = ui.Alert(ui.Tip, "In a real DAO, this button opens Adena",
			"This example has no DAO behind it, so nothing is sent. The call would be:\n\n"+ui.CodeBlock("bash", c.Command("mykey")))
	}
	voteButtons := ui.Buttons(
		ui.Button("Vote yes", req.With("vote", "yes")+"#proposal-12-plant-a-shared-orchard", ui.Variant(ui.Success)),
		ui.Button("Vote no", req.With("vote", "no")+"#proposal-12-plant-a-shared-orchard", ui.Variant(ui.Caution)),
		ui.Button("Abstain", req.With("vote", "abstain")+"#proposal-12-plant-a-shared-orchard", ui.Outline),
	)
	months := []string{"Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}
	var members []ui.Entry
	power := []float64{180, 140, 95, 60, 52, 40}
	for i, p := range power {
		members = append(members, ui.Entry{Addr: exampleAddrs[i], Value: strconv.Itoa(int(p)) + " votes", Score: p})
	}

	return ui.Page(
		ui.Title("Garden DAO", "Members of a fictional garden club decide together how the shared treasury is spent."),
		ui.Stats(
			ui.Stat{Label: "Members", Icon: "users", Value: "86", Delta: "+5", Trend: ui.Up, Note: "this month"},
			ui.Stat{Label: "Treasury", Icon: "coins", Value: "48.2K", Note: "GNOT"},
			ui.Stat{Label: "Open proposals", Icon: "document", Value: "2"},
			ui.Stat{Label: "Turnout", Icon: "check-circle", Value: "71%", Delta: "+6 pts", Trend: ui.Up, Note: "last 10 votes"},
		),
		ui.Section("Proposal 12: Plant a shared orchard",
			ui.Proposal{
				Status: "Voting", Kind: ui.Info, Ends: "in 2 days", Asks: "2,500 GNOT",
				Text: "Buy twenty fruit trees and plant them along the east fence. Members who help plant get first pick of the harvest.",
				Yes:  41, No: 12, Abstain: 5, Quorum: 60,
				Actions: []string{voteButtons},
				Details: ui.Changes(
					ui.Change{Field: "Treasury", Before: "48,200 GNOT", After: "45,700 GNOT"},
					ui.Change{Field: "Orchard budget", After: "2,500 GNOT"},
					ui.Change{Field: "Spending limit", Before: "3,000 GNOT", After: "3,000 GNOT"},
				),
			}.String(),
			voted,
		),
		ui.Section("Proposal 13: Move meetings to Saturdays",
			ui.Badges(ui.B("Voting", ui.Info), ui.BP("ends", "in 6 days", ui.Note)),
			chart.Bullet("Quorum", 19, 60, 86, chart.Options{Suffix: " votes"}),
			ui.Steps(
				ui.Step{Title: "Proposed", Text: "by alice, Dec 7.", Done: true},
				ui.Step{Title: "Voting", Text: "until Dec 15."},
				ui.Step{Title: "Executed", Text: "if it passes, the calendar realm updates itself."},
			),
		),
		ui.Section("Where the treasury sits",
			chart.Segments("", []chart.Point{{"Reserve", 30000}, {"Garden upkeep", 9200}, {"Events", 4800}, {"Tools", 2700}, {"Grants", 1500}}, chart.Options{Suffix: " GNOT"}),
		),
		ui.Section("How the treasury moves",
			chart.Bars("Treasury flows (GNOT)", months, []chart.Series{
				{Name: "Dues in", Values: []float64{3200, 3400, 3350, 3900, 4100, 4300}},
				{Name: "Spent", Values: []float64{1200, 2800, 900, 4500, 1600, 2500}},
			}, chart.Options{}),
		),
		ui.Section("Members by voting power",
			ui.Columns(
				ui.Profile{
					Addr: exampleAddrs[0], Name: "alice", Role: "Founding member, treasurer",
					Facts:   []string{"Voting power", "180 votes", "Joined", "Jul 1", "Proposals", "4 made, 3 passed"},
					Bio:     "Runs the seed swap and keeps the books.",
					Actions: []string{ui.Button("Delegate to alice", req.With("delegate", "alice")+"#proposal-12-plant-a-shared-orchard", ui.Outline)},
				}.String(),
				ui.Leaderboard(members...),
			),
		),
		ui.Section("History", ui.Timeline(
			ui.Event{Title: "Proposal 11 passed: compost bins", When: "Nov 28", Text: "52 yes, 4 no. 600 GNOT paid to the supplier.", Kind: ui.Success},
			ui.Event{Title: "Proposal 10 rejected: paid newsletter", When: "Nov 12", Text: "18 yes, 39 no.", Kind: ui.Caution},
			ui.Event{Title: "Proposal 9 expired: tool library", When: "Oct 30", Text: "Did not reach quorum (44 of 60).", Kind: ui.Warning},
			ui.Event{Title: "DAO created", When: "Jul 1", Text: "Twelve founding members.", Kind: ui.Info, Icon: "flag"},
		)),
	)
}

func statusExample(req ui.Request) string {
	blocks := wave(21, 48, 5100, 900, 0)
	blocks[31] = 11800
	blocks[32] = 9400
	var bt []float64
	for _, b := range blocks {
		bt = append(bt, b/1000)
	}
	hours := make([]string, 48)
	for i := range hours {
		hours[i] = strconv.Itoa(i%24) + ":00"
	}
	vals := []exampleValidator{
		{"meadow", exampleAddrs[0], 99.98, true, wave(1, 14, 99, 1, 0.05)},
		{"orchard-1", exampleAddrs[1], 99.91, true, wave(2, 14, 98, 2, 0.1)},
		{"riverbank", exampleAddrs[2], 97.40, true, wave(3, 14, 99, 2, -0.2)},
		{"hilltop", exampleAddrs[3], 0, false, wave(4, 14, 95, 4, -2)},
	}
	var rows [][]string
	for _, v := range vals {
		st := ui.Mark(ui.Success, "signing")
		if !v.ok {
			st = ui.Mark(ui.Caution, "missed 212 blocks")
		} else if v.up < 99 {
			st = ui.Mark(ui.Warning, "slow")
		}
		up := "n/a"
		if v.up > 0 {
			up = ui.Decimal(v.up, 2) + "%"
		}
		// Two columns, so the chips and sparklines keep their size on a phone.
		rows = append(rows, []string{ui.User(v.addr, v.name) + " " + st, up + " " + chart.Sparkline(v.trend, 0, 0)})
	}
	return ui.Page(
		ui.Title("Network status", "A status page for a fictional chain, the kind a validator or an indexer could publish from its own realm."),
		ui.Alert(ui.Warning, "Degraded: one validator offline", "hilltop stopped signing at block 1,204,330. The chain is producing blocks with the other three."),
		ui.Stats(
			ui.Stat{Label: "Block height", Icon: "chart-bar", Value: "1.2M", Note: "block 1,204,542"},
			ui.Stat{Label: "Block time", Icon: "clock", Value: "5.1s", Delta: "+0.3s", Trend: ui.Up, Note: "last hour"},
			ui.Stat{Label: "Validators signing", Icon: "shield", Value: "3 of 4"},
			ui.Stat{Label: "Uptime, 30 days", Icon: "check-circle", Value: "99.95%"},
		),
		ui.Section("Block time, last 48 hours",
			chart.Line("Seconds per block", hours, []chart.Series{{Name: "Block time", Values: bt, Color: "#3B82C4"}}, chart.Options{Format: chart.Decimal, Suffix: "s"}),
		),
		ui.Section("Signing, last 30 days",
			chart.Tracker("hilltop", hilltopDays(), chart.Options{}),
			chart.Tracker("riverbank", riverbankDays(), chart.Options{}),
		),
		ui.Section("Validators",
			ui.Table{Columns: []ui.Column{{Title: "Validator"}, {Title: "Uptime, 14 days"}}, Rows: rows}.String(),
		),
		ui.Section("Incidents", ui.Timeline(
			ui.Event{Title: "hilltop offline", When: "today, 14:02", Text: "Investigating. No action needed from users.", Kind: ui.Caution},
			ui.Event{Title: "Slow blocks", When: "yesterday, 07:00", Text: "Block time rose to 11.8s for two hours during an upgrade.", Kind: ui.Warning},
			ui.Event{Title: "Upgrade to v1.8.1", When: "Dec 2", Text: "All validators upgraded without downtime.", Kind: ui.Success},
		)),
	)
}

// hilltopDays and riverbankDays are made-up daily signing records.
func hilltopDays() []chart.Tick {
	return days(func(i int) chart.State {
		switch {
		case i >= 28:
			return chart.Down
		case i == 12:
			return chart.Degraded
		}
		return chart.OK
	})
}

func riverbankDays() []chart.Tick {
	return days(func(i int) chart.State {
		switch i {
		case 3, 4, 19, 27:
			return chart.Degraded
		case 0:
			return chart.Unknown
		}
		return chart.OK
	})
}

func days(state func(int) chart.State) []chart.Tick {
	end := exampleEnd
	ticks := make([]chart.Tick, 30)
	for i := range ticks {
		ticks[i] = chart.Tick{Label: end.AddDate(0, 0, i-29).Format("Jan 2"), State: state(i)}
	}
	return ticks
}

func bountyExample(req ui.Request) string {
	card := func(title, reward, who, text string) ui.Card {
		body := ui.Badges(ui.BP("reward", reward, ui.Success))
		if who != "" {
			body += ui.Text(who) + "\n\n"
		}
		return ui.Card{Title: title, Body: body + ui.Text(text), Href: req.With("bounty", title) + "#bounty"}
	}
	picked := ""
	if b := req.Get("bounty"); b != "" {
		picked = ui.Alert(ui.Note, b, "A real board would show the bounty's page here, with a Claim button that opens Adena. This example has nothing behind it.")
	}
	return ui.Page(
		ui.Title("Bounty board", "A fictional community pays members for work. Anyone can claim an open bounty; reviewers approve the payout."),
		ui.Stats(
			ui.Stat{Label: "Open", Icon: "document", Value: "3", Note: "1,150 GNOT"},
			ui.Stat{Label: "In progress", Icon: "clock", Value: "2"},
			ui.Stat{Label: "Paid this season", Icon: "coins", Value: "4,800", Note: "GNOT"},
		),
		ui.Section("Board",
			ui.Board(
				ui.Lane{Title: "Open", Cards: []ui.Card{
					card("Translate the docs to Spanish", "500 GNOT", "", "All of the getting-started guide."),
					card("Logo for the garden club", "400 GNOT", "", "SVG, works on light and dark."),
					card("Fix the calendar realm", "250 GNOT", "", "Saturdays show as Sundays."),
				}},
				ui.Lane{Title: "In progress", Cards: []ui.Card{
					card("Seed swap realm", "1,200 GNOT", "claimed by "+ui.ShortAddress(exampleAddrs[1]), "Due Dec 20."),
					card("Video walkthrough", "300 GNOT", "claimed by "+ui.ShortAddress(exampleAddrs[4]), "Due Dec 14."),
				}},
				ui.Lane{Title: "Paid", Cards: []ui.Card{
					card("Compost bin guide", "600 GNOT", "paid to "+ui.ShortAddress(exampleAddrs[2]), "Nov 28."),
				}},
			),
			picked,
		),
		ui.Section("Budget this season",
			chart.Bullet("Spent of the season budget", 4800, 8000, 8000, chart.Options{Suffix: " GNOT"}),
			chart.Segments("", []chart.Point{{"Code", 2400}, {"Docs", 1300}, {"Design", 700}, {"Video", 400}}, chart.Options{Suffix: " GNOT"}),
		),
		ui.Section("Payouts",
			ui.Records(
				ui.Record{Summary: ui.ShortAddress(exampleAddrs[2]) + " was paid 600 GNOT", When: "Nov 28", Kind: ui.Success,
					Fields: []string{"Bounty", "Compost bin guide", "Approved by", "alice and bob", "Block", "1,198,402"}},
				ui.Record{Summary: ui.ShortAddress(exampleAddrs[0]) + " was paid 1,800 GNOT", When: "Nov 15", Kind: ui.Success,
					Fields: []string{"Bounty", "Membership realm", "Approved by", "bob and carol", "Block", "1,176,950"}},
				ui.Record{Summary: "Payout to " + ui.ShortAddress(exampleAddrs[3]) + " rejected", When: "Nov 9", Kind: ui.Caution,
					Fields: []string{"Bounty", "Newsletter template", "Reason", "Work did not match the brief"}},
			),
		),
	)
}

func aboutExample(slug string) string {
	if slug == "govdao" {
		return ui.FoldedAlert(ui.Note, "About this page", "Everything here is read from this chain's GovDAO and validator realms when the page loads. The code is in "+
			ui.Link("govdao.gno", ui.RealmURL(pkgPath)+"$source&file=govdao.gno")+".")
	}
	return ui.FoldedAlert(ui.Note, "About this page", "The numbers here are made up to show the layout. "+
		ui.Link("BRICK", bricksURL(""))+" is a live app whose numbers are real, and "+ui.Link("GovDAO, live", ui.RealmURL(pkgPath)+":examples/govdao")+" reads the real GovDAO. The code for this page is in "+
		ui.Link("examples.gno", ui.RealmURL(pkgPath)+"$source&file=examples.gno")+".")
}

// exampleValidator is one row of the network status example.
type exampleValidator struct {
	name, addr string
	up         float64
	ok         bool
	trend      []float64
}
