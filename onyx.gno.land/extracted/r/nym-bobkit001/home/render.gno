package home

import (
	"gno.land/p/nym-bobkit001/action/v1"
	"gno.land/p/nym-bobkit001/ui/v1"
	"gno.land/r/nym-bobkit001/bricks/v1"
)

// pkg is one of Bob's packages, as the home page lists it.
type pkg struct {
	name, icon, path, about, docs string
}

func packages() []pkg {
	return []pkg{
		{"UI components", "grid-squares", "gno.land/p/nym-bobkit001/ui/v1", "Layout, stat cards, sortable tables, leaderboards, timelines, proposals, boards, alerts, navigation and safe text. Every function returns markdown.", "layout"},
		{"Charts", "chart-bar", "gno.land/p/nym-bobkit001/chart/v0", "Bar, line, area, donut, heatmap, calendar, gauge, sparkline and uptime charts, drawn on chain as SVG.", "charts"},
		{"Actions", "hand", "gno.land/p/nym-bobkit001/action/v1", "Sign buttons that open Adena on the page, a review card for the call, and typed forms.", "actions"},
		{"Diagrams", "share", "gno.land/p/nym-bobkit001/diagram/v0", "Flowcharts, state diagrams with the live state marked, trees and Sankey charts, in light or dark, plus sequence diagrams that gnoweb draws.", "diagrams"},
		{"SVG engine", "code", "gno.land/p/nym-bobkit001/svg/v0", "The small, safe SVG writer the charts and badges use, with the color palette.", ""},
	}
}

func galleryURL(route string) string {
	u := ui.RealmURL(galleryPath)
	if route != "" {
		u += ":" + route
	}
	return u
}

// Render draws the home page. It has no other routes.
func Render(path string) string {
	req := ui.ParseRequest(ui.RealmURL(pkgPath), path)
	if req.Route != "" {
		return ui.Page(ui.Empty("search", "Page not found", "Bob's home has one page.", ui.Button("Bob home", req.Path(""))))
	}
	return ui.Page(
		ui.Hero("Bob", "A UI kit for gno.land realm pages. Stat cards, charts, tables and buttons that open a wallet, all drawn by your realm's Render. No frontend to host.",
			ui.Button("Open the gallery", galleryURL("")),
			ui.Button("Build your first page", galleryURL("start"), ui.Outline),
			ui.Button("Try the demo app", ui.RealmURL(bricksPath), ui.Outline),
		),
		newSection(),
		liveSection(),
		ui.Section("See it",
			ui.Cards(2,
				ui.Card{Icon: "book", Title: "Gallery", Href: galleryURL(""), Action: "Open the gallery", Body: "Every component live next to the code that draws it."},
				ui.Card{Icon: "playground", Title: "Playground", Href: galleryURL("playground"), Action: "Try it", Body: "Try a component with your own values and copy the code."},
				ui.Card{Icon: "share", Title: "Diagrams", Href: diagramsURL, Action: "See the diagrams", Body: "A live state diagram and Sankey chart for any address on BRICK, flowcharts, a site map and a sequence diagram."},
				ui.Card{Icon: "browser", Title: "Example pages", Href: galleryURL("examples"), Action: "See the examples", Body: "A token dashboard, a DAO, a bounty board, a status page and the chain's live GovDAO, each built with Bob."},
			),
		),
		ui.Section("The packages", packageCards()),
		ui.Section("Build with it",
			ui.Cards(3,
				ui.Card{Icon: "rocket", Title: "Start", Href: galleryURL("start"), Action: "Read the guide", Body: "Import the packages and return a page. Nothing to install."},
				ui.Card{Icon: "file", Title: "Starter realm", Href: repoURL + "/tree/main/r/bob/dev/starter/v0", Action: "Open on GitHub", Body: "A complete small realm to copy: stats, a chart, a searchable table, a form and a sign button."},
				ui.Card{Icon: "ai", Title: "For AI assistants", Href: repoURL + "/blob/main/llms.txt", Action: "Open llms.txt", Body: "One file with the guide, the gnoweb rules, a tested example and every function Bob has."},
			),
		),
		ui.Footer("Bob is open source. "+ui.Link("Source on GitHub", repoURL)+" · "+ui.Link("Try it on the onyx-1 testnet", testnetURL)+" · "+ui.Link("Read this realm's code", ui.RealmURL(pkgPath)+"$source")),
	)
}

func packageCards() string {
	var cards []ui.Card
	for _, p := range packages() {
		cards = append(cards, ui.Card{
			Icon:   p.icon,
			Title:  p.name,
			Href:   ui.RealmURL(p.path),
			Action: "Read the code",
			Body:   ui.Code("import \""+p.path+"\"") + "\n\n" + ui.Text(p.about),
			Footer: docsLink(p.docs),
		})
	}
	return ui.Cards(2, cards...)
}

// newSection lists the owner's links, or nothing when there are none.
func newSection() string {
	if len(links) == 0 {
		return ""
	}
	var items []string
	for _, l := range links {
		item := ui.Link(l.Title, l.Href)
		if l.Note != "" {
			item += ": " + ui.Text(l.Note)
		}
		items = append(items, item)
	}
	return ui.Section("New", ui.List(items...))
}

func docsLink(section string) string {
	switch section {
	case "":
		return ""
	case "diagrams":
		return ui.Link("See them live", diagramsURL)
	}
	return ui.Link("See them in the gallery", galleryURL(section))
}

// liveSection proves the kit on the page itself: BRICK's numbers, read from
// its realm as this page renders, and a button that signs a real claim.
// Before anyone has claimed, it invites the first claim instead of showing
// zeros.
func liveSection() string {
	claim := action.SignButton("Claim 100 BRICK", action.Call{Pkg: bricksPath, Func: "Claim", Gas: 50_000_000})
	open := ui.Button("Open BRICK", ui.RealmURL(bricksPath), ui.Outline)
	note := ui.Paragraph("The claim opens in Adena, where you check it and approve. It needs a little GNOT on the same network for the fee.")
	holders := bricks.Holders()
	if holders == 0 {
		return ui.Section("Live on this page",
			ui.Empty("coins", "Be the first to claim BRICK", "BRICK is a free token whose whole page is built with Bob. This button signs a real claim, and this section then shows its holders and supply, read from the chain each time the page loads.", ui.Buttons(claim, open)),
			note,
		)
	}
	return ui.Section("Live on this page",
		ui.Paragraph("These numbers come from the BRICK realm each time this page loads, and the button signs a real call. Both are Bob components."),
		ui.Stats(
			ui.Stat{Label: "BRICK holders", Icon: "users", Value: ui.Number(int64(holders))},
			ui.Stat{Label: "BRICK supply", Icon: "coins", Value: ui.Amount(bricks.TotalSupply(), bricks.Decimals)},
		),
		ui.Buttons(claim, open),
		note,
	)
}
