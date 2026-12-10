// Package ui is Bob's component library for realm pages.
//
// A realm's Render function returns markdown, and gnoweb turns it into the
// page. Package ui returns that markdown: headers, cards, stat tiles, tables,
// tabs, alerts, badges and more, built on the gno-* tags gnoweb ships
// (gno-columns, gno-frame, gno-button, gno-icon, gno-details, alerts) and on
// SVG images for anything markdown cannot draw.
//
//	func Render(path string) string {
//		return ui.Page(
//			ui.Title("Treasury", "Live balances and flows"),
//			ui.Stats(
//				ui.Stat{Label: "Balance", Value: "12,400 GNOT", Icon: "wallet"},
//				ui.Stat{Label: "Members", Value: "38", Delta: "+3", Trend: ui.Up},
//			),
//		)
//	}
//
// Safe by default. Every string argument documented as text is escaped, so a
// user's name or message cannot inject markup. Arguments documented as
// markdown (a card body, a table cell) are trusted: build them from other
// ui components, or from user text passed through ui.Text first. Either
// way, no argument can break the structure around it: a table cell cannot
// open a new column and a card body cannot close its card.
//
// Block components end with a blank line, so they concatenate safely;
// inline components (Badge, Icon, Button, Link) return a single line.
package ui
