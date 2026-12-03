// Package dots draws unit charts for gnoweb: charts where every mark
// stands for one thing, or for a round number of things, so a reader
// can count what the chart claims.
//
//	svg := dots.Grid(dots.GridSpec{Total: 64, Solid: 23})
//	return dots.Image(svg, "64 people, 23 came back")
//
// There are two marks. A solid dot is the group the chart is about and
// a ring is the rest. Charts have no background and use two colours
// chosen to read on both the light and the dark gnoweb theme, because
// an SVG shown as an image cannot see which theme the page is in.
//
// Everything is integer arithmetic and plain string building. The
// package keeps no state and imports only the standard library.
package dots
