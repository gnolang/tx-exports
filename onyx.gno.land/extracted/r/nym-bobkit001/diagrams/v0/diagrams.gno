// Package diagrams shows Bob's diagram package on real data: the claim
// state of any address on BRICK and where its BRICK went, a flowchart that leads to the right Bob
// component, the packages Bob is built from, and what a sign button does.
// It has no functions to call and holds nothing.
package diagrams

import (
	"strings"
	"time"

	"gno.land/p/nym-bobkit001/action/v1"
	"gno.land/p/nym-bobkit001/diagram/v0"
	"gno.land/p/nym-bobkit001/ui/v1"
	"gno.land/r/nym-bobkit001/bricks/v1"
)

const (
	homePath    = "gno.land/r/nym-bobkit001/home"
	galleryPath = "gno.land/r/nym-bobkit001/gallery/v1"
	bricksPath  = "gno.land/r/nym-bobkit001/bricks/v1"
	diagramPkg  = "gno.land/p/nym-bobkit001/diagram/v0"
)

var pkgPath string

func init(cur realm) {
	pkgPath = cur.PkgPath()
}

func gallery(route string) string {
	return ui.RealmURL(galleryPath) + ":" + route
}

// Render has one page; ?addr= shows that address's claim state.
func Render(path string) string {
	req := ui.ParseRequest(ui.RealmURL(pkgPath), path)
	if req.Route != "" {
		return ui.Page(ui.Empty("search", "Page not found", "This realm has one page.", ui.Button("Diagrams", req.Path(""))))
	}
	return ui.Page(
		ui.Breadcrumb(ui.Crumb{Label: "Bob", Href: ui.RealmURL(homePath)}, ui.Crumb{Label: "Diagrams"}),
		ui.Hero("Diagrams", "Flowcharts, state diagrams, trees and Sankey charts drawn on chain in your light or dark theme, and sequence diagrams that gnoweb draws itself. Every node can link somewhere, and every diagram has a text version for screen readers.",
			ui.Button("Read the package", ui.RealmURL(diagramPkg)),
			ui.Button("Bob home", ui.RealmURL(homePath), ui.Outline),
		),
		claimSection(req),
		flowSection(req),
		chooserSection(),
		importsSection(),
		mapSection(),
		sequenceSection(),
		ui.Section("What gnoweb draws and what Bob adds",
			ui.Paragraph("gnoweb draws five Mermaid diagram types itself: sequence, pie, chart, timeline and kanban. Bob's charts already cover the last four, so this package adds what was missing."),
			ui.List(
				"Flowcharts and state diagrams: "+ui.Bold("laid out on chain")+", with loops, labels and the current state marked.",
				"Trees: "+ui.Bold("hierarchies")+" such as a site map.",
				"Sankey charts: "+ui.Bold("where value went")+", each band as wide as its amount.",
				"Sequence diagrams: "+ui.Bold("written as Mermaid")+" with every label escaped, so text from users can never break them.",
				"Links on nodes: "+ui.Bold("pages that drill down")+".",
			),
		),
		ui.Footer(ui.Link("Bob home", ui.RealmURL(homePath))+" · "+ui.Link("Gallery", ui.RealmURL(galleryPath))+" · "+ui.Link("Read this realm's code", ui.RealmURL(pkgPath)+"$source")),
	)
}

// claimSection is a live state diagram: where an address stands with the
// BRICK faucet, read from BRICK as the page renders.
func claimSection(req ui.Request) string {
	addr := strings.TrimSpace(req.Get("addr"))
	m := claimMachine()
	note := ""
	switch {
	case addr == "":
		note = ui.Paragraph("Enter an address to see where it stands. The diagram marks its state, read from the BRICK realm as this page loads.")
	case !address(addr).IsValid():
		note = ui.Alert(ui.Warning, "Not an address", "Check it and try again: a gno.land address starts with g1.")
	default:
		a := address(addr)
		m.Current = claimState(a)
		note = ui.Paragraph(ui.Address(addr) + " has claimed " + ui.Plural(int64(bricks.ClaimsOf(a)), "time", "times") + " and holds " + ui.Amount(bricks.BalanceOf(a), bricks.Decimals) + " BRICK.")
		if m.Current == "cooling" {
			wait := bricks.NextClaim(a) - time.Now().Unix()
			note += ui.Paragraph("It can claim again in about " + ui.Plural((wait+59)/60, "minute", "minutes") + ".")
		}
	}
	form := action.Form{Fields: []action.Field{
		action.Input{Name: "addr", Label: "Address, g1…", Value: addr},
	}}.String()
	return ui.Section("Where a BRICK claim stands",
		diagram.State("The BRICK faucet", m, diagram.Options{}),
		note,
		form,
		ui.Details("Code", ui.CodeBlock("go", claimCode), false),
	)
}

func claimMachine() diagram.Machine {
	return diagram.Machine{
		States: []diagram.Node{
			{ID: "new", Label: "Never claimed"},
			{ID: "cooling", Label: "Waiting an hour"},
			{ID: "ready", Label: "Can claim again", Href: ui.RealmURL(bricksPath)},
		},
		Transitions: []diagram.Edge{
			{From: "new", To: "cooling", Label: "Claim"},
			{From: "cooling", To: "ready", Label: "an hour passes", Dashed: true},
			{From: "ready", To: "cooling", Label: "Claim"},
		},
		Start: "new",
	}
}

func claimState(a address) string {
	switch {
	case bricks.ClaimsOf(a) == 0:
		return "new"
	case bricks.NextClaim(a) > time.Now().Unix():
		return "cooling"
	}
	return "ready"
}

const claimCode = `m := diagram.Machine{
	States: []diagram.Node{
		{ID: "new", Label: "Never claimed"},
		{ID: "cooling", Label: "Waiting an hour"},
		{ID: "ready", Label: "Can claim again", Href: "/r/nym-bobkit001/bricks/v1"},
	},
	Transitions: []diagram.Edge{
		{From: "new", To: "cooling", Label: "Claim"},
		{From: "cooling", To: "ready", Label: "an hour passes", Dashed: true},
		{From: "ready", To: "cooling", Label: "Claim"},
	},
	Start:   "new",
	Current: claimState(addr), // read from BRICK as the page renders
}
diagram.State("The BRICK faucet", m, diagram.Options{})`

// flowSection is a Sankey chart of where an address's BRICK came from and
// went, read from BRICK as the page renders. All BRICK is minted by
// claims, so what an address holds beyond its claims was sent to it, and
// what it claimed but no longer holds it sent on.
func flowSection(req ui.Request) string {
	addr := strings.TrimSpace(req.Get("addr"))
	intro := ui.Paragraph("A Sankey chart: each band is as wide as the BRICK it carries.")
	if addr == "" || !address(addr).IsValid() {
		nodes, flows := exampleFlows()
		return ui.Section("Where value went",
			intro,
			ui.Paragraph("Enter an address above to see where its BRICK came from and went. Until then, a month of a DAO treasury, with made up numbers:"),
			diagram.Sankey("A DAO treasury, one month (example)", nodes, flows, diagram.Options{Suffix: " GNOT"}),
			ui.Details("Code", ui.CodeBlock("go", flowCode), false),
		)
	}
	a := address(addr)
	claimed := int64(bricks.ClaimsOf(a)) * bricks.ClaimAmount
	held := bricks.BalanceOf(a)
	others := bricks.TotalSupply() - claimed
	if claimed == 0 && held == 0 {
		return ui.Section("Where value went", intro,
			ui.Empty("coins", "No BRICK yet", "This address has never claimed or received BRICK, so there is nothing to draw.", ui.Button("Claim on BRICK", ui.RealmURL(bricksPath))),
		)
	}
	kept := held
	if claimed < kept {
		kept = claimed
	}
	unit := float64(bricks.ClaimAmount) / 100 // one BRICK
	short := addr[:6] + "…" + addr[len(addr)-4:]
	nodes := []diagram.Node{
		{ID: "faucet", Label: "Faucet", Href: ui.RealmURL(bricksPath)},
		{ID: "others", Label: "Everyone else"},
		{ID: "addr", Label: short},
		{ID: "held", Label: "Still held"},
		{ID: "sent", Label: "Sent on"},
	}
	var flows []diagram.Amount
	add := func(from, to string, v int64) {
		if v > 0 {
			flows = append(flows, diagram.Amount{From: from, To: to, Value: float64(v) / unit})
		}
	}
	add("faucet", "addr", claimed)
	add("faucet", "others", others)
	add("others", "addr", held-kept)
	add("addr", "held", held)
	add("addr", "sent", claimed-kept)
	return ui.Section("Where value went",
		intro,
		diagram.Sankey("Where "+short+"'s BRICK went", nodes, flows, diagram.Options{Suffix: " BRICK"}),
		ui.Paragraph("Read from BRICK as this page loads: what it claimed, what others sent it, what it still holds and what it sent on."),
		ui.Details("Code", ui.CodeBlock("go", flowCode), false),
	)
}

func exampleFlows() ([]diagram.Node, []diagram.Amount) {
	return []diagram.Node{
		{ID: "fees", Label: "Swap fees"},
		{ID: "grants", Label: "Grants"},
		{ID: "treasury", Label: "Treasury"},
		{ID: "dev", Label: "Development"},
		{ID: "audits", Label: "Audits"},
		{ID: "ops", Label: "Operations"},
		{ID: "kept", Label: "Kept"},
	}, []diagram.Amount{
		{From: "fees", To: "treasury", Value: 42000},
		{From: "grants", To: "treasury", Value: 18000},
		{From: "treasury", To: "dev", Value: 26000},
		{From: "treasury", To: "audits", Value: 9000},
		{From: "treasury", To: "ops", Value: 7000},
		{From: "treasury", To: "kept", Value: 18000},
	}
}

const flowCode = `nodes := []diagram.Node{
	{ID: "fees", Label: "Swap fees"},
	{ID: "grants", Label: "Grants"},
	{ID: "treasury", Label: "Treasury"},
	{ID: "dev", Label: "Development"},
	// ...
}
flows := []diagram.Amount{
	{From: "fees", To: "treasury", Value: 42000},
	{From: "grants", To: "treasury", Value: 18000},
	{From: "treasury", To: "dev", Value: 26000},
	// ...
}
diagram.Sankey("A DAO treasury, one month", nodes, flows, diagram.Options{Suffix: " GNOT"})`

// chooserSection is a flowchart whose answers link to the gallery.
func chooserSection() string {
	nodes := []diagram.Node{
		{ID: "q", Label: "What does the page show?", Shape: diagram.Decision},
		{ID: "stats", Label: "Stat cards", Href: gallery("data"), Color: "#3B82C4"},
		{ID: "charts", Label: "Charts", Href: gallery("charts"), Color: "#3B82C4"},
		{ID: "tables", Label: "Sortable tables", Href: gallery("data"), Color: "#3B82C4"},
		{ID: "sign", Label: "Sign buttons", Href: gallery("actions"), Color: "#3B82C4"},
		{ID: "flow", Label: "Diagrams", Href: ui.RealmURL(diagramPkg), Color: "#3B82C4"},
	}
	edges := []diagram.Edge{
		{From: "q", To: "stats", Label: "a few numbers"},
		{From: "q", To: "charts", Label: "change over time"},
		{From: "q", To: "tables", Label: "a list"},
		{From: "q", To: "sign", Label: "something to do"},
		{From: "q", To: "flow", Label: "a process"},
	}
	return ui.Section("Which Bob component do I need?",
		ui.Paragraph("A flowchart whose answers lead somewhere: each one links to its part of the gallery."),
		diagram.Flow("", nodes, edges, diagram.Options{Direction: diagram.Right, LinksLabel: "Go to"}),
		ui.Details("Code", ui.CodeBlock("go", chooserCode), false),
	)
}

const chooserCode = `nodes := []diagram.Node{
	{ID: "q", Label: "What does the page show?", Shape: diagram.Decision},
	{ID: "stats", Label: "Stat cards", Href: "/r/nym-bobkit001/gallery/v1:data"},
	{ID: "charts", Label: "Charts", Href: "/r/nym-bobkit001/gallery/v1:charts"},
	// ...
}
edges := []diagram.Edge{
	{From: "q", To: "stats", Label: "a few numbers"},
	{From: "q", To: "charts", Label: "change over time"},
	// ...
}
diagram.Flow("", nodes, edges, diagram.Options{Direction: diagram.Right, LinksLabel: "Go to"})`

// importsSection draws what Bob's packages import: a graph, since several
// packages share one import.
func importsSection() string {
	pkg := func(name string) string { return ui.RealmURL("gno.land/p/nym-bobkit001/" + name) }
	nodes := []diagram.Node{
		{ID: "realm", Label: "Your realm", Shape: diagram.Round},
		{ID: "action", Label: "action/v1", Href: pkg("action/v1"), Color: "#3B82C4"},
		{ID: "diagram", Label: "diagram/v0", Href: pkg("diagram/v0"), Color: "#3B82C4"},
		{ID: "chart", Label: "chart/v0", Href: pkg("chart/v0"), Color: "#3B82C4"},
		{ID: "ui", Label: "ui/v1", Href: pkg("ui/v1"), Color: "#8B5CF6"},
		{ID: "svg", Label: "svg/v0", Href: pkg("svg/v0"), Color: "#D9773A"},
	}
	edges := []diagram.Edge{
		{From: "realm", To: "action"}, {From: "realm", To: "diagram"}, {From: "realm", To: "chart"}, {From: "realm", To: "ui"},
		{From: "action", To: "ui"}, {From: "diagram", To: "ui"}, {From: "diagram", To: "svg"},
		{From: "ui", To: "svg"}, {From: "chart", To: "svg"},
	}
	return ui.Section("What Bob is built from",
		ui.Paragraph("The packages a realm imports to use Bob and what they import in turn. Shared imports make it a graph, so this is a flowchart: the layout puts each package below everything that needs it."),
		diagram.Flow("", nodes, edges, diagram.Options{LinksLabel: "Read the code of"}),
		ui.Details("Code", ui.CodeBlock("go", importsCode), false),
	)
}

const importsCode = `nodes := []diagram.Node{
	{ID: "realm", Label: "Your realm", Shape: diagram.Round},
	{ID: "ui", Label: "ui/v1", Href: ui.RealmURL("gno.land/p/nym-bobkit001/ui/v1")},
	{ID: "svg", Label: "svg/v0", Href: ui.RealmURL("gno.land/p/nym-bobkit001/svg/v0")},
	// ...
}
edges := []diagram.Edge{
	{From: "realm", To: "ui"}, {From: "ui", To: "svg"},
	// ...
}
diagram.Flow("", nodes, edges, diagram.Options{})`

// mapSection is a tree: every page of Bob, each a link.
func mapSection() string {
	g := func(route string) string { return gallery(route) }
	root := diagram.TreeNode{Label: "Bob", Href: ui.RealmURL(homePath), Children: []diagram.TreeNode{
		{Label: "Gallery", Href: ui.RealmURL(galleryPath), Children: []diagram.TreeNode{
			{Label: "Start", Href: g("start")},
			{Label: "Examples", Href: g("examples"), Children: []diagram.TreeNode{
				{Label: "Token", Href: g("examples/token")},
				{Label: "DAO", Href: g("examples/dao")},
				{Label: "GovDAO", Href: g("examples/govdao")},
				{Label: "Bounties", Href: g("examples/bounties")},
				{Label: "Status", Href: g("examples/status")},
			}},
			{Label: "Playground", Href: g("playground")},
			{Label: "Icons", Href: g("icons")},
		}},
		{Label: "Diagrams", Href: ui.RealmURL(pkgPath)},
		{Label: "BRICK", Href: ui.RealmURL(bricksPath)},
	}}
	return ui.Section("Every page of Bob",
		ui.Paragraph("A tree is for a real hierarchy, like a site map. Each page in it is a link."),
		diagram.Tree("", root, diagram.Options{Direction: diagram.Right, LinksLabel: "Go to"}),
		ui.Details("Code", ui.CodeBlock("go", mapCode), false),
	)
}

const mapCode = `root := diagram.TreeNode{Label: "Bob", Href: "/r/nym-bobkit001/home", Children: []diagram.TreeNode{
	{Label: "Gallery", Href: "/r/nym-bobkit001/gallery/v1", Children: []diagram.TreeNode{
		{Label: "Start", Href: "/r/nym-bobkit001/gallery/v1:start"},
		{Label: "Examples", Href: "/r/nym-bobkit001/gallery/v1:examples", Children: []diagram.TreeNode{ /* ... */ }},
		// ...
	}},
	{Label: "Diagrams", Href: "/r/nym-bobkit001/diagrams/v0"},
	{Label: "BRICK", Href: "/r/nym-bobkit001/bricks/v1"},
}}
diagram.Tree("", root, diagram.Options{Direction: diagram.Right})`

// sequenceSection shows a sign button's round trip, drawn by gnoweb.
func sequenceSection() string {
	s := diagram.Sequence("Pressing Claim 100 BRICK")
	s.Actor("you", "You").Participant("web", "gnoweb").Participant("adena", "Adena").Participant("brick", "BRICK realm")
	s.Call("you", "web", "press the sign button")
	s.Reply("web", "you", "the call, filled in")
	s.Call("you", "adena", "sign it")
	s.Reply("adena", "you", "shows the call to check")
	s.Call("adena", "brick", "Claim(), signed by you")
	s.Alt("no claim in the last hour")
	s.Reply("brick", "you", "100 BRICK")
	s.Else("claimed less than an hour ago")
	s.Reply("brick", "you", "refused: claim again later")
	s.End()
	return ui.Section("What a sign button does",
		ui.Paragraph("A sequence diagram, written by the package and drawn by gnoweb, so it follows your light or dark theme."),
		s.Numbered().String(),
		ui.Details("Code", ui.CodeBlock("go", sequenceCode), false),
	)
}

const sequenceCode = `s := diagram.Sequence("Pressing Claim 100 BRICK")
s.Actor("you", "You").Participant("web", "gnoweb").Participant("adena", "Adena").Participant("brick", "BRICK realm")
s.Call("you", "web", "press the sign button")
s.Reply("web", "you", "the call, filled in")
s.Call("you", "adena", "sign it")
s.Reply("adena", "you", "shows the call to check")
s.Call("adena", "brick", "Claim(), signed by you")
s.Alt("no claim in the last hour")
s.Reply("brick", "you", "100 BRICK")
s.Else("claimed less than an hour ago")
s.Reply("brick", "you", "refused: claim again later")
s.End()
out := s.Numbered().String()`
