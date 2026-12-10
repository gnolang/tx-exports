// Package gallery is the home of Bob, a UI kit for gno.land realm pages:
// documentation where every component is shown live next to the code
// that draws it, an icon browser, and a playground to try components
// with your own values.
package gallery

import (
	"strings"

	"gno.land/p/nym-bobkit001/action/v0"
	"gno.land/p/nym-bobkit001/chart/v0"
	"gno.land/p/nym-bobkit001/ui/v0"
	"gno.land/p/nt/ownable/v0"
)

// bricksPath is the demo realm. Keep in step with r/bob/bricks.
const bricksPath = "gno.land/r/nym-bobkit001/bricks/v0"

var (
	pkgPath string
	owner   *ownable.Ownable
	// signer is the signing page the gallery's demo buttons open.
	signer string
)

func init(cur realm) {
	pkgPath = cur.PkgPath()
	owner = ownable.NewWithAddress(cur.Previous().Address())
}

// SetSigner points the gallery's sign buttons at another signing page.
// Owner only; an empty URL goes back to Bob's default.
func SetSigner(cur realm, url string) {
	owner.AssertOwnedBy(cur.Previous().Address())
	if url != "" && !action.ValidSigner(url) {
		panic("gallery: signer must be an https URL without a query")
	}
	signer = url
}

// Owner is the address that may move the signing page.
func Owner() address { return owner.Owner() }

// Render routes: "" (home), a section slug ("start", "layout", "data",
// "charts", "actions", "feedback", "text"), "examples[/name]", "icons" and
// "playground[/component]".
func Render(path string) string {
	req := ui.ParseRequest(ui.RealmURL(pkgPath), path)
	route := req.Route
	switch {
	case route == "":
		return home(req)
	case route == "icons":
		return iconsPage(req)
	case route == "examples" || strings.HasPrefix(route, "examples/"):
		return examplesPage(req, strings.TrimPrefix(strings.TrimPrefix(route, "examples"), "/"))
	case route == "playground" || strings.HasPrefix(route, "playground/"):
		return playground(req, strings.TrimPrefix(strings.TrimPrefix(route, "playground"), "/"))
	}
	for _, s := range sections() {
		if s.slug == route {
			return sectionPage(req, s)
		}
	}
	return ui.Page(
		nav(req, ""),
		ui.Empty("search", "Page not found", "The gallery has no page called "+route+".", ui.Button("Gallery home", req.Path(""))),
	)
}

func bricksURL(route string) string {
	u := ui.RealmURL(bricksPath)
	if route != "" {
		u += ":" + route
	}
	return u
}

func demoCall(fn string, args ...action.Arg) action.Call {
	return action.Call{Pkg: bricksPath, Func: fn, Args: args, Signer: signer, Gas: 50_000_000}
}

func nav(req ui.Request, active string) string {
	// See it and try it first, then the component reference.
	tabs := []ui.Tab{{Label: "Home", Href: req.Path("")}}
	for _, s := range sections() {
		tabs = append(tabs, ui.Tab{Label: s.title, Href: req.Path(s.slug)})
		if s.slug == "start" {
			tabs = append(tabs,
				ui.Tab{Label: "Examples", Href: req.Path("examples")},
				ui.Tab{Label: "Playground", Href: req.Path("playground")},
			)
		}
	}
	tabs = append(tabs, ui.Tab{Label: "Icons", Href: req.Path("icons")})
	crumbs := []ui.Crumb{{Label: "Bob", Href: req.Path("")}}
	if active != "" {
		crumbs[0] = ui.Crumb{Label: "Bob", Href: req.Path("")}
		crumbs = append(crumbs, ui.Crumb{Label: titleOf(active)})
	} else {
		crumbs[0].Href = ""
	}
	return ui.Page(ui.Breadcrumb(crumbs...), ui.Tabs(req.Path(active), tabs...))
}

func titleOf(slug string) string {
	switch slug {
	case "icons":
		return "Icons"
	case "playground":
		return "Playground"
	case "examples":
		return "Examples"
	}
	for _, s := range sections() {
		if s.slug == slug {
			return s.title
		}
	}
	return slug
}

func home(req ui.Request) string {
	var kit []ui.Card
	for _, s := range sections() {
		kit = append(kit, ui.Card{Icon: s.icon, Title: s.title, Href: req.Path(s.slug), Action: "Read the docs", Body: ui.Text(s.intro)})
	}
	kit = append(kit,
		ui.Card{Icon: "grid", Title: "Icons", Href: req.Path("icons"), Action: "Browse icons", Body: ui.Text("All 497 icons gnoweb can draw, searchable, with their names.")},
		ui.Card{Icon: "edit", Title: "Playground", Href: req.Path("playground"), Action: "Try it", Body: ui.Text("Try a component with your own values and copy the code.")},
	)
	var examples []ui.Card
	for _, e := range examplePages() {
		examples = append(examples, ui.Card{Icon: e.icon, Title: e.title, Href: req.Path("examples/" + e.slug), Action: "View page", Body: ui.Text(e.intro)})
	}
	return ui.Page(
		nav(req, ""),
		ui.Hero("Bob builds realm pages",
			"A UI kit for gno.land. Stat cards, charts, tables, leaderboards and buttons that open a wallet, all drawn by your realm's Render. No frontend to host: wallet signing goes through one small static page.",
			ui.Button("Try the demo app", bricksURL("")),
			ui.Button("Build your first page", req.Path("start"), ui.Outline),
			ui.Button("See the examples", req.Path("examples"), ui.Outline),
			ui.Button("Open the playground", req.Path("playground"), ui.Outline),
		),
		ui.Section("This is a realm page",
			ui.Paragraph("Everything below is markdown returned by this realm's Render and drawn by gnoweb. No scripts, no server, no build step."),
			showcase(),
			ui.Details("The code for this section", ui.CodeBlock("go", showcaseCode), false),
		),
		ui.Section("Whole pages built with Bob", ui.Cards(3, examples...)),
		ui.Section("Before and after",
			ui.Columns(
				ui.Heading(3, "Before")+ui.Paragraph("Most realm pages today are a title and a list of numbers.")+beforeSample(),
				ui.Heading(3, "After")+ui.Paragraph("The same data, a few lines of Bob later.")+sampleBar(),
			),
		),
		ui.Section("What is in the kit", ui.Cards(3, kit...)),
		ui.Section("Try it live",
			ui.Markdown(ui.Link("BRICK", bricksURL(""))+" is a free test token whose whole page is built with Bob. Claim some: the button opens a page that checks the call against the chain and hands it to Adena. You need a little GNOT on the same network for the fee."),
			ui.Buttons(action.SignButton("Claim 100 BRICK", demoCall("Claim")), ui.Button("Open BRICK", bricksURL(""), ui.Outline)),
		),
		ui.Section("Safe by default",
			ui.List(
				"Text arguments are escaped: a user name cannot turn into a link, an image or a button.",
				"Markdown arguments are kept inside their component, so an unbalanced tag cannot break the page.",
				"Charts are SVG images drawn on chain, with alt text that says what they show.",
				"Sign buttons open a page that checks the call against the chain before your wallet sees it.",
			),
		),
		footer(),
	)
}

// showcase is the home page's live sample. Keep showcaseCode in step.
func showcase() string {
	days := []string{"Dec 3", "Dec 4", "Dec 5", "Dec 6", "Dec 7", "Dec 8", "Dec 9"}
	return ui.Stats(
		ui.Stat{Label: "Holders", Icon: "users", Value: "1,231", Delta: "+48", Trend: ui.Up, Note: "this month"},
		ui.Stat{Label: "Transfers today", Icon: "send", Value: "312", Delta: "+9%", Trend: ui.Up},
		ui.Stat{Label: "Supply", Icon: "coins", Value: "1M", Note: "ACRN"},
	) + ui.Columns(
		chart.Line("Transfers per day", days, []chart.Series{{Name: "Transfers", Values: []float64{180, 210, 196, 260, 244, 281, 312}}}, chart.Options{Area: true, Width: 440, Height: 220}),
		chart.Gauge("Rewards paid this week", 4200, 5000, 0, chart.Options{Width: 300, Height: 170, Suffix: " ACRN"}),
	) + ui.Leaderboard(
		ui.Entry{Addr: "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", Name: "treasury", Value: "412,000 ACRN", Score: 412000},
		ui.Entry{Addr: "g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj", Name: "alice", Value: "238,500 ACRN", Score: 238500},
		ui.Entry{Addr: "g1manfred47kzduec920z88wfr64ylksmdcedlf5", Value: "120,400 ACRN", Score: 120400},
	)
}

const showcaseCode = `ui.Stats(
	ui.Stat{Label: "Holders", Icon: "users", Value: "1,231", Delta: "+48", Trend: ui.Up, Note: "this month"},
	ui.Stat{Label: "Transfers today", Icon: "send", Value: "312", Delta: "+9%", Trend: ui.Up},
	ui.Stat{Label: "Supply", Icon: "coins", Value: "1M", Note: "ACRN"},
) + ui.Columns(
	chart.Line("Transfers per day", days, []chart.Series{{Name: "Transfers", Values: perDay}}, chart.Options{Area: true}),
	chart.Gauge("Rewards paid this week", 4200, 5000, 0, chart.Options{Suffix: " ACRN"}),
) + ui.Leaderboard(
	ui.Entry{Addr: treasury, Name: "treasury", Value: "412,000 ACRN", Score: 412000},
	ui.Entry{Addr: alice, Name: "alice", Value: "238,500 ACRN", Score: 238500},
	ui.Entry{Addr: carol, Value: "120,400 ACRN", Score: 120400},
)`

func beforeSample() string {
	return "\n**Token: BRICK**  \nHolders: 1234  \nSupply: 2400000  \nClaims today: 87\n\nClaims: Mon 12, Tue 30, Wed 22, Thu 41\n"
}

func footer() string {
	return ui.Footer("Bob is open source. " + ui.Link("Read this realm's code", ui.RealmURL(pkgPath)+"$source") + " · " + ui.Link("Demo app", bricksURL("")) + " · " + ui.Link("Source on GitHub", "https://github.com/gnopulse/bob"))
}
