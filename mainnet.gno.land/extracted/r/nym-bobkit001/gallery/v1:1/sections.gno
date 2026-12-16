package gallery

import (
	"strconv"

	"gno.land/p/nym-bobkit001/action/v1"
	"gno.land/p/nym-bobkit001/chart/v0"
	"gno.land/p/nym-bobkit001/ui/v1"
)

type section struct {
	slug, title, icon, intro string
	examples                 []example
}

// example is one live demo. code is what the reader copies; demo draws
// the same thing. Keep the two in step.
type example struct {
	title, note, code string
	demo              func(req ui.Request) string
}

func sections() []section {
	return []section{
		{slug: "start", title: "Start", icon: "rocket", intro: "Install nothing: import the packages and return a page.", examples: startExamples()},
		{slug: "layout", title: "Layout", icon: "grid-squares", intro: "Titles, sections, columns, cards, heroes and grids.", examples: layoutExamples()},
		{slug: "data", title: "Data", icon: "table", intro: "Stat cards, sortable tables, leaderboards, timelines, badges, progress bars and steps.", examples: dataExamples()},
		{slug: "charts", title: "Charts", icon: "chart-bar", intro: "Bar, line, area, donut, heatmap, calendar, gauge and sparkline charts drawn on chain.", examples: chartExamples()},
		{slug: "actions", title: "Actions", icon: "hand", intro: "Buttons that open a wallet, forms, and links to function pages.", examples: actionExamples()},
		{slug: "feedback", title: "Feedback", icon: "info-circle", intro: "Alerts, folded notes, details and empty states.", examples: feedbackExamples()},
		{slug: "text", title: "Text and identity", icon: "user", intro: "Safe text, numbers, amounts, addresses and identicons.", examples: textExamples()},
	}
}

func sectionPage(req ui.Request, s section) string {
	out := ui.Page(nav(req, s.slug), ui.Title(s.title, s.intro))
	for _, ex := range s.examples {
		body := []string{}
		if ex.note != "" {
			body = append(body, ui.Paragraph(ex.note))
		}
		body = append(body, ex.demo(req), ui.Details("Code", ui.CodeBlock("go", ex.code), false))
		out += ui.Section(ex.title, body...)
	}
	return out + footer()
}

func sampleBar() string {
	return chart.Bar("Claims per day", []chart.Point{{"Mon", 12}, {"Tue", 30}, {"Wed", 22}, {"Thu", 41}, {"Fri", 38}}, chart.Options{Width: 420, Height: 200, ShowValues: true})
}

func startExamples() []example {
	return []example{
		{
			title: "Add Bob to a realm",
			note:  "Add the imports, then build Render out of Bob calls. Each returns markdown, so you can mix them with your own text.",
			code: `import "gno.land/p/nym-bobkit001/ui/v1"

func Render(path string) string {
	return ui.Page(
		ui.Title("Hello", "My first Bob page"),
		ui.Alert(ui.Tip, "It works", "This box was drawn by Bob."),
	)
}`,
			demo: func(ui.Request) string {
				return ui.Page(ui.Heading(3, "Hello"), ui.Paragraph("My first Bob page"), ui.Alert(ui.Tip, "It works", "This box was drawn by Bob."))
			},
		},
		{
			title: "A whole realm to copy",
			note:  "The repository has a complete small realm built with Bob: a guestbook with stat cards, a chart, a searchable paged table, an empty state, a form with validation, and a sign button with a review of the call. Copy the folder, rename it, and change the pages.",
			code: `// r/bob/dev/starter/v0/starter.gno (excerpt)
func Render(path string) string {
	req := ui.ParseRequest(ui.RealmURL(pkgPath), path)
	switch req.Route {
	case "":
		return home(req)   // stats, chart, search form, table, pager
	case "sign":
		return signPage(req) // form, validation, action.Review
	}
	return ui.Page(nav(req), ui.Empty("search", "Page not found", "", ui.Button("Back", req.Path(""))))
}`,
			demo: func(ui.Request) string {
				return ui.Buttons(ui.Button("Open the starter on GitHub", "https://github.com/gnopulse/bob/tree/main/r/bob/dev/starter/v0"))
			},
		},
		{
			title: "Routes and query parameters",
			note:  "ui.ParseRequest splits Render's path into a route and query values, and builds links back to your realm. Forms submit to the same place.",
			code: `func Render(path string) string {
	req := ui.ParseRequest("/r/me/app", path)
	switch req.Route {
	case "holders":
		page := req.Int("page", 1, 1, 100)
		return holders(page)
	}
	return home(req.Path("holders", "page", "2")) // /r/me/app:holders?page=2
}`,
			demo: func(req ui.Request) string {
				return ui.KeyValue(
					"Route", ui.Code(req.Route),
					"Link to page 2", ui.Code(req.Path("holders", "page", "2")),
					"Same page, sorted", ui.Code(req.With("sort", "balance")),
				)
			},
		},
		{
			title: "Rules worth knowing",
			code: `// Text arguments are escaped. Markdown arguments are trusted:
ui.Bold(userName)                 // safe for any input
ui.Card{Body: ui.Text(userBio)}   // escape user text before passing it as markdown
ui.UserMarkdown(userPost)         // or sanitize a user's markdown`,
			demo: func(ui.Request) string {
				return ui.List(
					"Arguments named label, title or text are plain text and always escaped.",
					"Arguments named body or md are markdown you trust; wrap user input in ui.Text or ui.UserMarkdown.",
					"Charts and badges are images; gnoweb shows one image per line, so Bob draws groups as one image.",
					"Keep stat values short (\"2.4M\"); put units in Note.",
					"Columns do not nest: Stats, Cards and Grid are column layouts themselves, so place them outside ui.Columns.",
				)
			},
		},
	}
}

func layoutExamples() []example {
	return []example{
		{
			title: "Hero",
			code: `ui.Hero("Build realm pages that look like apps",
	"Cards, charts, tables and one-click actions, in a few lines of Gno.",
	ui.Button("Get started", "/r/nym-bobkit001/gallery/v1:start"),
	ui.Button("Source", "/r/nym-bobkit001/gallery/v1$source", ui.Outline),
)`,
			demo: func(req ui.Request) string {
				return ui.Hero("Build realm pages that look like apps",
					"Cards, charts, tables and one-click actions, in a few lines of Gno.",
					ui.Button("Get started", req.Path("start")),
					ui.Button("Source", ui.RealmURL(pkgPath)+"$source", ui.Outline),
				)
			},
		},
		{
			title: "Cards",
			note:  "Cards(perRow, ...) lays cards out in rows of up to four. A card with Href makes its title a link.",
			code: `ui.Cards(3,
	ui.Card{Icon: "chart-bar", Title: "Charts", Body: "Drawn on chain as SVG."},
	ui.Card{Icon: "table", Title: "Tables", Body: "Sortable and paginated."},
	ui.Card{Icon: "hand", Title: "Actions", Body: "Buttons that open Adena.", Footer: "[Learn more](/r/nym-bobkit001/gallery/v1:actions)"},
)`,
			demo: func(req ui.Request) string {
				return ui.Cards(3,
					ui.Card{Icon: "chart-bar", Title: "Charts", Body: "Drawn on chain as SVG."},
					ui.Card{Icon: "table", Title: "Tables", Body: "Sortable and paginated."},
					ui.Card{Icon: "hand", Title: "Actions", Body: "Buttons that open Adena.", Footer: ui.Link("Learn more", req.Path("actions"))},
				)
			},
		},
		{
			title: "Board",
			note:  "Lanes side by side, like a kanban board. gnoweb stacks them on a phone. Moving a card is a signed call in your realm, not drag and drop. Up to four lanes.",
			code: `ui.Board(
	ui.Lane{Title: "Open", Cards: []ui.Card{{Title: "Translate the docs", Body: "500 GNOT", Href: "#board"}}},
	ui.Lane{Title: "In progress", Cards: []ui.Card{{Title: "Seed swap realm", Body: "1,200 GNOT"}}},
	ui.Lane{Title: "Done"},
)`,
			demo: func(ui.Request) string {
				return ui.Board(
					ui.Lane{Title: "Open", Cards: []ui.Card{{Title: "Translate the docs", Body: "500 GNOT", Href: "#board"}}},
					ui.Lane{Title: "In progress", Cards: []ui.Card{{Title: "Seed swap realm", Body: "1,200 GNOT"}}},
					ui.Lane{Title: "Done"},
				)
			},
		},
		{
			title: "Columns and grids",
			note:  "Columns puts blocks side by side; gnoweb stacks them on small screens. Grid fills rows of a fixed width.",
			code: `ui.Columns(
	ui.Heading(3, "Left")+ui.Paragraph("Anything goes in a column."),
	ui.Heading(3, "Right")+ui.List("Even lists", "and charts"),
)
ui.Grid(4, "One", "Two", "Three", "Four", "Five")`,
			demo: func(ui.Request) string {
				return ui.Columns(
					ui.Heading(3, "Left")+ui.Paragraph("Anything goes in a column."),
					ui.Heading(3, "Right")+ui.List("Even lists", "and charts"),
				) + ui.Grid(4, "One", "Two", "Three", "Four", "Five")
			},
		},
		{
			title: "Frame, quote, divider and lists",
			code: `ui.Frame(ui.Paragraph("A frame draws a box around its content."))
ui.Quote("Simple things should be simple.")
ui.Divider()
ui.NumberedList("Install Adena", "Claim BRICK", "Send some to a friend")`,
			demo: func(ui.Request) string {
				return ui.Page(
					ui.Frame(ui.Paragraph("A frame draws a box around its content.")),
					ui.Quote("Simple things should be simple."),
					ui.Divider(),
					ui.NumberedList("Install Adena", "Claim BRICK", "Send some to a friend"),
				)
			},
		},
		{
			title: "Navigation",
			note:  "Tabs mark the active tab by its link. Pager shows a window of pages around the current one.",
			code: `ui.Breadcrumb(ui.Crumb{Label: "Bob", Href: "/r/nym-bobkit001/gallery/v1"}, ui.Crumb{Label: "Layout"})
ui.Tabs(current, ui.Tab{Label: "Overview", Href: a}, ui.Tab{Label: "Holders", Href: b})
ui.Pager(3, 12, func(p int) string { return req.Path("holders", "page", strconv.Itoa(p)) })`,
			demo: func(req ui.Request) string {
				return ui.Page(
					ui.Breadcrumb(ui.Crumb{Label: "Bob", Href: req.Path("")}, ui.Crumb{Label: "Layout"}),
					ui.Tabs(req.Path("layout"), ui.Tab{Label: "Overview", Href: req.Path("layout")}, ui.Tab{Label: "Holders", Href: req.Path("data")}),
					ui.Pager(3, 12, func(p int) string { return req.Path("layout", "page", ui.Number(int64(p))) }),
				)
			},
		},
	}
}

func dataExamples() []example {
	return []example{
		{
			title: "Stat cards",
			code: `ui.Stats(
	ui.Stat{Label: "Holders", Icon: "users", Value: "1,234", Delta: "+12%", Trend: ui.Up, Note: "this week"},
	ui.Stat{Label: "Supply", Icon: "coins", Value: "2.4M", Note: "BRICK"},
	ui.Stat{Label: "Fees", Icon: "receipt", Value: "87", Delta: "-4%", Trend: ui.Down},
)`,
			demo: func(ui.Request) string {
				return ui.Stats(
					ui.Stat{Label: "Holders", Icon: "users", Value: "1,234", Delta: "+12%", Trend: ui.Up, Note: "this week"},
					ui.Stat{Label: "Supply", Icon: "coins", Value: "2.4M", Note: "BRICK"},
					ui.Stat{Label: "Fees", Icon: "receipt", Value: "87", Delta: "-4%", Trend: ui.Down},
				)
			},
		},
		{
			title: "Sortable table",
			note:  "Give columns a SortKey and the table a SortLink: headers become links that sort, and click again to flip. Sorting itself is yours, so it can use an index instead of sorting on every view. Cells are markdown.",
			code: `ui.Table{
	Columns: []ui.Column{{Title: "Holder", SortKey: "name"}, {Title: "Balance", Align: ui.Right, SortKey: "balance"}, {Title: "Status"}},
	Rows: rows, // [][]string
	SortBy: req.Get("sort"), Desc: req.Get("order") == "desc",
	SortLink: func(key string, desc bool) string { return req.With("sort", key, "order", order(desc)) },
	Empty: "No holders yet.",
}.String()`,
			demo: func(req ui.Request) string {
				data := []holderRow{
					{"alice", "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 120_000, "active"},
					{"bob", "g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj", 48_500, "idle"},
					{"carol", "g1manfred47kzduec920z88wfr64ylksmdcedlf5", 1_200, "active"},
				}
				sortBy := req.Get("sort")
				desc := req.Get("order") == "desc"
				less := func(a, b holderRow) bool {
					if sortBy == "name" {
						return a.name < b.name
					}
					return a.bal < b.bal
				}
				if sortBy != "" {
					for i := 1; i < len(data); i++ {
						for j := i; j > 0 && less(data[j], data[j-1]); j-- {
							data[j], data[j-1] = data[j-1], data[j]
						}
					}
					if desc {
						for i, j := 0, len(data)-1; i < j; i, j = i+1, j-1 {
							data[i], data[j] = data[j], data[i]
						}
					}
				}
				var rows [][]string
				for _, r := range data {
					st := ui.Mark(ui.Success, r.status)
					if r.status == "idle" {
						st = ui.Mark(ui.Note, r.status)
					}
					rows = append(rows, []string{ui.User(r.addr, r.name), ui.Number(r.bal), st})
				}
				return ui.Table{
					Columns: []ui.Column{{Title: "Holder", SortKey: "name"}, {Title: "Balance", Align: ui.Right, SortKey: "balance"}, {Title: "Status"}},
					Rows:    rows,
					SortBy:  sortBy,
					Desc:    desc,
					SortLink: func(key string, d bool) string {
						o := "asc"
						if d {
							o = "desc"
						}
						return req.With("sort", key, "order", o)
					},
				}.String()
			},
		},
		{
			title: "Leaderboard",
			note:  "Medals for the top three, identicons for addresses, and a bar against the leader. For page two and beyond, LeaderboardPage takes the first rank and the overall leader's score.",
			code: `ui.Leaderboard(
	ui.Entry{Addr: "g1jg8m…sqf5", Name: "alice", Value: "1,204 BRICK", Score: 1204},
	ui.Entry{Addr: "g1us84…njlj", Value: "880 BRICK", Score: 880},
	ui.Entry{Name: "carol", Value: "312 BRICK", Score: 312},
	ui.Entry{Name: "dave", Value: "95 BRICK", Score: 95},
)`,
			demo: func(ui.Request) string {
				return ui.Leaderboard(
					ui.Entry{Addr: "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", Name: "alice", Value: "1,204 BRICK", Score: 1204},
					ui.Entry{Addr: "g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj", Value: "880 BRICK", Score: 880},
					ui.Entry{Name: "carol", Value: "312 BRICK", Score: 312},
					ui.Entry{Name: "dave", Value: "95 BRICK", Score: 95},
				)
			},
		},
		{
			title: "Timeline",
			note:  "Events with an icon for their kind: proposals, releases, incidents, milestones.",
			code: `ui.Timeline(
	ui.Event{Title: "Proposal 4 passed", When: "Dec 8", Text: "Claims rise to 100 BRICK.", Kind: ui.Success},
	ui.Event{Title: "Faucet paused", When: "Dec 6", Text: "For one hour, during an upgrade.", Kind: ui.Warning},
	ui.Event{Title: "BRICK launched", When: "Dec 1", Kind: ui.Info, Icon: "rocket"},
)`,
			demo: func(ui.Request) string {
				return ui.Timeline(
					ui.Event{Title: "Proposal 4 passed", When: "Dec 8", Text: "Claims rise to 100 BRICK.", Kind: ui.Success},
					ui.Event{Title: "Faucet paused", When: "Dec 6", Text: "For one hour, during an upgrade.", Kind: ui.Warning},
					ui.Event{Title: "BRICK launched", When: "Dec 1", Kind: ui.Info, Icon: "rocket"},
				)
			},
		},
		{
			title: "Records",
			note:  "A vertical list for transactions, proposals and members. It reads better than a wide table on a phone. Records with fields fold open; the folded line is plain text, because gnoweb allows nothing else there.",
			code: `ui.Records(
	ui.Record{Summary: "alice sent 12 BRICK to bob", When: "2h ago", Kind: ui.Info,
		Fields: []string{"From", "alice", "To", "bob", "Block", "1,204"}},
	ui.Record{Summary: "carol claimed 100 BRICK", When: "3h ago", Kind: ui.Success,
		Fields: []string{"Block", "1,180"}},
	ui.Record{Summary: "A record without fields stays one line", Kind: ui.Note},
)`,
			demo: func(ui.Request) string {
				return ui.Records(
					ui.Record{Summary: "alice sent 12 BRICK to bob", When: "2h ago", Kind: ui.Info,
						Fields: []string{"From", "alice", "To", "bob", "Block", "1,204"}},
					ui.Record{Summary: "carol claimed 100 BRICK", When: "3h ago", Kind: ui.Success,
						Fields: []string{"Block", "1,180"}},
					ui.Record{Summary: "A record without fields stays one line", Kind: ui.Note},
				)
			},
		},
		{
			title: "Changes",
			note:  "What a proposal or an upgrade would change, field by field, so a voter sees the effect before signing. Values are plain text.",
			code: `ui.Changes(
	ui.Change{Field: "Claim amount", Before: "100 BRICK", After: "150 BRICK"},
	ui.Change{Field: "Pause guardian", After: "alice"},
	ui.Change{Field: "Legacy faucet", Before: "on"},
)`,
			demo: func(ui.Request) string {
				return ui.Changes(
					ui.Change{Field: "Claim amount", Before: "100 BRICK", After: "150 BRICK"},
					ui.Change{Field: "Pause guardian", After: "alice"},
					ui.Change{Field: "Legacy faucet", Before: "on"},
				)
			},
		},
		{
			title: "Proposal",
			note:  "A governance proposal in one card: status, deadline and ask, the vote against quorum, actions, and what it changes folded underneath.",
			code: `ui.Proposal{
	ID: "4", Title: "Raise the claim to 150 BRICK", Status: "Voting", Kind: ui.Info,
	Ends: "in 2 days", Text: "Claims have been steady for a week; this tests a bigger faucet.",
	Yes: 41, No: 12, Abstain: 5, Quorum: 60,
	Actions: []string{ui.Buttons(ui.Button("Vote yes", "#proposal", ui.Variant(ui.Success)), ui.Button("Vote no", "#proposal", ui.Outline))},
	Details: ui.Changes(ui.Change{Field: "Claim amount", Before: "100 BRICK", After: "150 BRICK"}),
}.String()`,
			demo: func(ui.Request) string {
				return ui.Proposal{
					ID: "4", Title: "Raise the claim to 150 BRICK", Status: "Voting", Kind: ui.Info,
					Ends: "in 2 days", Text: "Claims have been steady for a week; this tests a bigger faucet.",
					Yes: 41, No: 12, Abstain: 5, Quorum: 60,
					Actions: []string{ui.Buttons(ui.Button("Vote yes", "#proposal", ui.Variant(ui.Success)), ui.Button("Vote no", "#proposal", ui.Outline))},
					Details: ui.Changes(ui.Change{Field: "Claim amount", Before: "100 BRICK", After: "150 BRICK"}),
				}.String()
			},
		},
		{
			title: "Profile",
			note:  "A person or member: identicon, name, role, a few facts, a short bio and actions.",
			code: `ui.Profile{
	Addr: "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", Name: "alice", Role: "Founding member",
	Facts: []string{"Voting power", "180 votes", "Joined", "Jul 1"},
	Bio:   "Runs the seed swap and keeps the books.",
	Actions: []string{ui.Button("Delegate", "#profile", ui.Outline)},
}.String()`,
			demo: func(ui.Request) string {
				return ui.Profile{
					Addr: "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", Name: "alice", Role: "Founding member",
					Facts:   []string{"Voting power", "180 votes", "Joined", "Jul 1"},
					Bio:     "Runs the seed swap and keeps the books.",
					Actions: []string{ui.Button("Delegate", "#profile", ui.Outline)},
				}.String()
			},
		},
		{
			title: "Permissions",
			note:  "Who can do what in a realm, before anyone trusts it: the owner's powers, what anyone can do, approved spenders, and what nobody can do. It is a list, so it reads well on a phone. BRICK's overview and account pages use it.",
			code: `ui.Permissions(
	ui.Permission{Who: ui.Link("owner", ownerURL), Can: "Pause new claims", Limit: "for up to 7 days", Kind: ui.Warning},
	ui.Permission{Can: "Claim 100 BRICK", Limit: "once an hour", Kind: ui.Info},
	ui.Permission{Who: ui.Link(ui.ShortAddress(spender), accountURL), Can: "Move your BRICK", Limit: "50 BRICK left", Action: ui.Link("Revoke", revokeURL), Kind: ui.Warning},
	ui.Permission{Who: ui.Italic("Nobody"), Can: "Freeze accounts or take BRICK back", Limit: "not in the code", Kind: ui.Success},
)`,
			demo: func(ui.Request) string {
				return ui.Permissions(
					ui.Permission{Who: ui.Link("owner", "#permissions"), Can: "Pause new claims", Limit: "for up to 7 days", Kind: ui.Warning},
					ui.Permission{Can: "Claim 100 BRICK", Limit: "once an hour", Kind: ui.Info},
					ui.Permission{Who: ui.Link("g1us84…njlj", "#permissions"), Can: "Move your BRICK", Limit: "50 BRICK left", Action: ui.Link("Revoke", "#permissions"), Kind: ui.Warning},
					ui.Permission{Who: ui.Italic("Nobody"), Can: "Freeze accounts or take BRICK back", Limit: "not in the code", Kind: ui.Success},
				)
			},
		},
		{
			title: "Badges, pills and status",
			note:  "A group of badges is drawn as one image, so they sit on one line. Images shrink in a narrow table cell on a phone, so in tables use Mark, a status written as an icon and words.",
			code: `ui.Badges(ui.B("Live", ui.Success), ui.B("Beta", ui.Info), ui.B("Paused", ui.Warning), ui.B("Failed", ui.Caution))
ui.Badges(ui.BP("version", "v0.1.0", ui.Info), ui.BP("tests", "142 passing", ui.Success))
ui.Status(ui.Success, "Validator online")
ui.Mark(ui.Warning, "slow") // for table cells`,
			demo: func(ui.Request) string {
				return ui.Page(
					ui.Badges(ui.B("Live", ui.Success), ui.B("Beta", ui.Info), ui.B("Paused", ui.Warning), ui.B("Failed", ui.Caution)),
					ui.Badges(ui.BP("version", "v0.1.0", ui.Info), ui.BP("tests", "142 passing", ui.Success)),
					ui.Status(ui.Success, "Validator online"),
					ui.Paragraph(ui.Mark(ui.Warning, "slow")),
				)
			},
		},
		{
			title: "Progress",
			code:  `ui.Progress(68, 100, "Funding goal", 0)`,
			demo:  func(ui.Request) string { return ui.Progress(68, 100, "Funding goal", 0) },
		},
		{
			title: "Key values and steps",
			code: `ui.KeyValue("Network", "onyx-1", "Realm", ui.Code("gno.land/r/nym-bobkit001/bricks/v1"))
ui.Steps(
	ui.Step{Title: "Install Adena", Done: true},
	ui.Step{Title: "Claim BRICK", Text: "100 every hour."},
	ui.Step{Title: "Send some"},
)`,
			demo: func(ui.Request) string {
				return ui.KeyValue("Network", "onyx-1", "Realm", ui.Code("gno.land/r/nym-bobkit001/bricks/v1")) +
					ui.Steps(
						ui.Step{Title: "Install Adena", Done: true},
						ui.Step{Title: "Claim BRICK", Text: "100 every hour."},
						ui.Step{Title: "Send some"},
					)
			},
		},
	}
}

func chartExamples() []example {
	days := []string{"Dec 1", "Dec 2", "Dec 3", "Dec 4", "Dec 5", "Dec 6", "Dec 7", "Dec 8", "Dec 9", "Dec 10"}
	return []example{
		{
			title: "Bar chart",
			note:  "Charts are SVG images drawn by your realm. Colors read on gnoweb's light and dark themes, and the alt text lists the values.",
			code: `chart.Bar("Claims per day", []chart.Point{{"Mon", 12}, {"Tue", 30}, {"Wed", 22}, {"Thu", 41}, {"Fri", 38}},
	chart.Options{ShowValues: true})`,
			demo: func(ui.Request) string {
				return chart.Bar("Claims per day", []chart.Point{{"Mon", 12}, {"Tue", 30}, {"Wed", 22}, {"Thu", 41}, {"Fri", 38}}, chart.Options{ShowValues: true})
			},
		},
		{
			title: "Grouped and stacked bars",
			code: `series := []chart.Series{{Name: "Deposits", Values: in}, {Name: "Withdrawals", Values: out}}
chart.Bars("Flows", weeks, series, chart.Options{})
chart.Bars("Fees by source", months, fees, chart.Options{Stacked: true, ShowValues: true, Prefix: "$"})`,
			demo: func(ui.Request) string {
				weeks := []string{"W1", "W2", "W3", "W4", "W5"}
				return chart.Bars("Flows", weeks, []chart.Series{{Name: "Deposits", Values: []float64{40, 52, 61, 48, 70}}, {Name: "Withdrawals", Values: []float64{20, 31, 25, 40, 33}}}, chart.Options{}) +
					"\n\n" + chart.Bars("Fees by source", []string{"Jan", "Feb", "Mar", "Apr"}, []chart.Series{{Name: "Swaps", Values: []float64{12, 18, 25, 22}}, {Name: "Mints", Values: []float64{5, 7, 6, 9}}}, chart.Options{Stacked: true, ShowValues: true, Prefix: "$"})
			},
		},
		{
			title: "Line and area",
			note:  "Long series are averaged down to 240 points (MaxPoints changes it, up to 1,000), so a chart stays the same size however much history it gets. For counts, set Sum: true so merged points add up instead of averaging. The alt text says how points were merged.",
			code: `chart.Line("Holders", days, []chart.Series{{Name: "Holders", Values: holders}}, chart.Options{Area: true})
chart.Line("Volume", days, []chart.Series{{Name: "BRICK", Values: a}, {Name: "GNOT", Values: b}}, chart.Options{Suffix: " GNOT"})`,
			demo: func(ui.Request) string {
				return chart.Line("Holders", days, []chart.Series{{Name: "Holders", Values: []float64{40, 52, 61, 70, 74, 90, 104, 111, 130, 152}}}, chart.Options{Area: true}) +
					"\n\n" + chart.Line("Volume", days, []chart.Series{{Name: "BRICK", Values: []float64{300, 320, 310, 360, 390, 420, 400, 450, 470, 520}}, {Name: "GNOT", Values: []float64{520, 540, 600, 580, 610, 650, 700, 690, 720, 760}}}, chart.Options{Suffix: " GNOT"})
			},
		},
		{
			title: "Donut and ranking",
			note:  "Donut merges slices beyond eight into Other. HBar suits rankings and long labels.",
			code: `chart.Donut("Supply by holder", points, chart.Options{})
chart.HBar("Top realms by calls", points, chart.Options{Format: chart.Integer})`,
			demo: func(ui.Request) string {
				return ui.Columns(
					chart.Donut("Supply by holder", []chart.Point{{"Treasury", 400000}, {"alice", 120000}, {"bob", 90000}, {"Others", 60000}}, chart.Options{Width: 420}),
					chart.HBar("Top realms by calls", []chart.Point{{"r/gnoswap/router", 48210}, {"r/bob/bricks", 21400}, {"r/sys/users", 4100}}, chart.Options{Width: 420, Format: chart.Integer}),
				)
			},
		},
		{
			title: "Heatmap",
			note:  "Shades a grid of values in four levels: activity by weekday and hour, volume by pool and day.",
			code:  `chart.Heatmap("Transfers by weekday and hour", weekdays, hours, counts, chart.Options{Format: chart.Integer})`,
			demo: func(ui.Request) string {
				rows := []string{"Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"}
				cols := []string{"0h", "3h", "6h", "9h", "12h", "15h", "18h", "21h"}
				vals := [][]float64{{1, 0, 2, 8, 12, 15, 11, 4}, {0, 1, 3, 9, 14, 18, 12, 5}, {1, 0, 2, 7, 13, 16, 10, 6}, {2, 1, 2, 10, 15, 20, 14, 7}, {1, 0, 1, 6, 11, 13, 16, 9}, {3, 2, 0, 2, 5, 7, 9, 8}, {2, 1, 0, 1, 4, 6, 7, 5}}
				return chart.Heatmap("Transfers by weekday and hour", rows, cols, vals, chart.Options{Format: chart.Integer})
			},
		},
		{
			title: "Activity calendar",
			note:  "One square per day, a column per week, like a contribution graph. Pass the first day's date and a value per day; the last 53 weeks are drawn.",
			code:  `chart.Calendar("Claims per day", firstDay, perDay, chart.Options{Format: chart.Integer})`,
			demo: func(ui.Request) string {
				vals := make([]float64, 182)
				for i := range vals {
					if i%7 != 5 && i%11 != 3 {
						vals[i] = float64((i*37)%13 + i/20)
					}
				}
				return chart.Calendar("Claims per day", exampleEnd.AddDate(0, 0, -181), vals, chart.Options{Format: chart.Integer})
			},
		},
		{
			title: "Gauge",
			note:  "A half ring for a single ratio: quorum, capacity, a health score. Below the warn ratio it turns orange.",
			code: `chart.Gauge("Quorum", 58, 60, 0.95, chart.Options{Suffix: " votes"})
chart.Gauge("Disk used", 412, 500, 0, chart.Options{Suffix: " GB"})`,
			demo: func(ui.Request) string {
				return ui.Columns(
					chart.Gauge("Quorum", 58, 60, 0.95, chart.Options{Suffix: " votes"}),
					chart.Gauge("Disk used", 412, 500, 0, chart.Options{Suffix: " GB"}),
				)
			},
		},
		{
			title: "Tracker",
			note:  "Intervals colored by health, like an uptime strip. Counts are written under it, so color is never the only signal. At most the last 90.",
			code: `chart.Tracker("Signing, last 30 days", ticks, chart.Options{})
// ticks := []chart.Tick{{Label: "Dec 1", State: chart.OK}, {Label: "Dec 2", State: chart.Down}, ...}`,
			demo: func(ui.Request) string {
				return chart.Tracker("Signing, last 30 days", demoTicks(), chart.Options{})
			},
		},
		{
			title: "Segments",
			note:  "One whole split into parts as a single bar, with values and shares in the legend. Smaller than a donut. Past eight parts, the smallest merge into Other.",
			code:  `chart.Segments("Treasury", []chart.Point{{"Reserve", 30000}, {"Upkeep", 9200}, {"Events", 4800}, {"Grants", 1500}}, chart.Options{Suffix: " GNOT"})`,
			demo: func(ui.Request) string {
				return chart.Segments("Treasury", []chart.Point{{"Reserve", 30000}, {"Upkeep", 9200}, {"Events", 4800}, {"Grants", 1500}}, chart.Options{Suffix: " GNOT"})
			},
		},
		{
			title: "Bullet",
			note:  "A value against a target: votes toward quorum, budget spent, capacity against a limit. The text says whether the target is reached.",
			code:  `chart.Bullet("Quorum", 58, 60, 86, chart.Options{Suffix: " votes"})`,
			demo: func(ui.Request) string {
				return chart.Bullet("Quorum", 58, 60, 86, chart.Options{Suffix: " votes"})
			},
		},
		{
			title: "Sparklines",
			note:  "A small trend for a table cell or a stat card. It turns red when the series ends lower than it started.",
			code: `ui.Table{Columns: cols, Rows: [][]string{
	{"BRICK", "0.42", chart.Sparkline([]float64{3, 4, 4, 6, 7, 9}, 0, 0)},
	{"GNS", "1.10", chart.Sparkline([]float64{9, 8, 8.5, 7, 6.2}, 0, 0)},
}}.String()`,
			demo: func(ui.Request) string {
				return ui.Table{Columns: []ui.Column{{Title: "Token"}, {Title: "Price", Align: ui.Right}, {Title: "7 days"}}, Rows: [][]string{
					{"BRICK", "0.42", chart.Sparkline([]float64{3, 4, 4, 6, 7, 9}, 0, 0)},
					{"GNS", "1.10", chart.Sparkline([]float64{9, 8, 8.5, 7, 6.2}, 0, 0)},
				}}.String()
			},
		},
	}
}

func actionExamples() []example {
	return []example{
		{
			title: "Sign button",
			note:  "A sign button links to the function's $help page with the call filled in. Adena opens that link itself and shows the call for the visitor to approve; without Adena the page shows the gnokey command. Set Signer to action.HostedSigner for a link that also works outside gnoweb. This one claims 100 BRICK in the demo app.",
			code: `c := action.Call{Pkg: "gno.land/r/nym-bobkit001/bricks/v1", Func: "Claim"}
action.SignButton("Claim 100 BRICK", c)`,
			demo: func(ui.Request) string {
				return ui.Buttons(action.SignButton("Claim 100 BRICK", demoCall("Claim")))
			},
		},
		{
			title: "Review before signing",
			note:  "Review lists the network, realm, function and each argument, with the sign button and the gnokey command underneath. Show it on the page a form leads to.",
			code: `c := action.Call{
	Pkg:  "gno.land/r/nym-bobkit001/bricks/v1",
	Func: "Transfer",
	Args: []action.Arg{action.A("to", to), action.A("amount", "2500000")},
}
action.Review("Send 2.5 BRICK", c)`,
			demo: func(ui.Request) string {
				return action.Review("Send 2.5 BRICK", demoCall("Transfer", action.A("to", "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"), action.A("amount", "2500000")))
			},
		},
		{
			title: "Forms",
			note:  "A form without Exec reloads your page with the values in the query, which is how a realm takes input. With Exec, the form calls that function: Adena signs it, and without Adena gnoweb shows the gnokey command.",
			code: `action.Form{Path: "send", Fields: []action.Field{
	action.Input{Name: "to", Label: "Recipient address", Required: true},
	action.Input{Name: "amount", Label: "Amount", Type: "number"},
	action.Select{Name: "token", Options: []string{"BRICK", "GNOT"}},
	action.Checkbox{Name: "memo", Label: "Add a memo"},
}}.String()`,
			demo: func(req ui.Request) string {
				return action.Form{Path: "actions", Fields: []action.Field{
					action.Input{Name: "to", Label: "Recipient address", Required: true},
					action.Input{Name: "amount", Label: "Amount", Type: "number"},
					action.Select{Name: "token", Options: []string{"BRICK", "GNOT"}},
					action.Checkbox{Name: "memo", Label: "Add a memo"},
				}}.String() + submitted(req)
			},
		},
		{
			title: "Function pages and gnokey",
			note:  "Every call also has gnoweb's own function page and a gnokey command, for visitors without Adena.",
			code: `action.HelpLink("Open the Claim function page", c)
ui.CodeBlock("bash", c.Command("mykey"))`,
			demo: func(ui.Request) string {
				c := demoCall("Claim")
				return ui.Markdown(action.HelpLink("Open the Claim function page", c)) + ui.CodeBlock("bash", c.Command("mykey"))
			},
		},
	}
}

// submitted echoes what the demo form sent, to show the round trip.
func submitted(req ui.Request) string {
	if !req.Has("to") && !req.Has("amount") {
		return ""
	}
	return ui.Alert(ui.Success, "The page received", ui.KeyValue(
		"to", ui.Code(req.Get("to")),
		"amount", ui.Code(req.Get("amount")),
		"token", ui.Code(req.Get("token")),
		"memo", ui.Code(req.Get("memo")),
	))
}

func feedbackExamples() []example {
	return []example{
		{
			title: "Alerts",
			code: `ui.Alert(ui.Tip, "Tip", "Claim again in an hour.")
ui.Alert(ui.Success, "Sent", "100 BRICK is on its way.")
ui.Alert(ui.Warning, "Check the address", "It has never received BRICK.")
ui.Alert(ui.Caution, "Mainnet", "This spends real GNOT.")`,
			demo: func(ui.Request) string {
				return ui.Page(
					ui.Alert(ui.Tip, "Tip", "Claim again in an hour."),
					ui.Alert(ui.Success, "Sent", "100 BRICK is on its way."),
					ui.Alert(ui.Warning, "Check the address", "It has never received BRICK."),
					ui.Alert(ui.Caution, "Mainnet", "This spends real GNOT."),
				)
			},
		},
		{
			title: "Folded alerts and details",
			code: `ui.FoldedAlert(ui.Note, "Why is there a cooldown?", "So one person cannot take all the BRICK.")
ui.Details("Show the raw numbers", ui.List("Claims: 87", "Transfers: 5,610"), false)`,
			demo: func(ui.Request) string {
				return ui.FoldedAlert(ui.Note, "Why is there a cooldown?", "So one person cannot take all the BRICK.") +
					ui.Details("Show the raw numbers", ui.List("Claims: 87", "Transfers: 5,610"), false)
			},
		},
		{
			title: "Empty state",
			note:  "Never show an empty table or a blank chart: say what is missing and what to do.",
			code: `ui.Empty("inbox", "No transfers yet", "Send some BRICK to see it here.", ui.Button("Send BRICK", sendURL))
chart.Bar("Claims", nil, chart.Options{Height: 140})`,
			demo: func(ui.Request) string {
				return ui.Empty("inbox", "No transfers yet", "Send some BRICK to see it here.", ui.Button("Send BRICK", bricksURL("send"))) +
					"\n\n" + chart.Bar("Claims", nil, chart.Options{Height: 140})
			},
		},
	}
}

func textExamples() []example {
	return []example{
		{
			title: "Safe text",
			note:  "Text escapes markdown, so whatever a user typed shows as typed. Paragraph escapes too; use Markdown for a paragraph built from Bold, Link and the other helpers, never from raw user input.",
			code: `ui.Text("**not bold** [not a link](javascript:alert(1))")
ui.Bold(name) + " " + ui.Italic(note) + " " + ui.Code(path)
ui.Link("Docs", "https://docs.gno.land") // unsafe links are dropped`,
			demo: func(ui.Request) string {
				return ui.Markdown(ui.Text("**not bold** [not a link](javascript:alert(1))")) +
					ui.Markdown(ui.Bold("alice")+" "+ui.Italic("first holder")+" "+ui.Code("gno.land/r/nym-bobkit001/bricks/v1")) +
					ui.Markdown(ui.Link("Docs", "https://docs.gno.land")+" "+ui.Link("this one is dropped", "javascript:alert(1)"))
			},
		},
		{
			title: "Numbers and amounts",
			code: `ui.Number(1234567)          // 1,234,567
ui.Amount(12500000, 6)      // 12.5
ui.Compact(2400000)         // 2.4M
ui.Percent(0.256, 1)        // 25.6%
ui.Plural(3, "claim", "claims") // 3 claims
ui.Ago(5400)                // 1h ago`,
			demo: func(ui.Request) string {
				return ui.KeyValue(
					"Number", ui.Number(1234567),
					"Amount", ui.Amount(12500000, 6),
					"Compact", ui.Compact(2400000),
					"Percent", ui.Percent(0.256, 1),
					"Plural", ui.Plural(3, "claim", "claims"),
					"Ago", ui.Ago(5400),
				)
			},
		},
		{
			title: "Addresses and identicons",
			note:  "Every address gets the same identicon everywhere, so people learn to recognise one another.",
			code: `ui.User("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", "alice")
ui.Address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
ui.Identicon("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 64)`,
			demo: func(ui.Request) string {
				return ui.Page(
					ui.User("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", "alice"),
					ui.Address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj"),
					ui.Identicon("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 64),
				)
			},
		},
	}
}

func demoTicks() []chart.Tick {
	ticks := make([]chart.Tick, 30)
	for i := range ticks {
		st := chart.OK
		switch {
		case i == 7 || i == 8:
			st = chart.Down
		case i%11 == 5:
			st = chart.Degraded
		}
		ticks[i] = chart.Tick{Label: "Day " + strconv.Itoa(i+1), State: st}
	}
	return ticks
}

// holderRow is one row of the sortable table demo. It sits at package level
// because the demo's sort closure takes it as a parameter.
type holderRow struct {
	name, addr string
	bal        int64
	status     string
}
