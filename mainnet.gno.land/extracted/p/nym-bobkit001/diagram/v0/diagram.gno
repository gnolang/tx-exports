// Package diagram draws boxes-and-arrows diagrams for realm pages: what
// gnoweb's own Mermaid support does not draw, and a safe way to write what
// it does.
//
//   - Flow draws a flowchart, laid out on chain: boxes, rounded steps,
//     decisions and labeled arrows, top to bottom or left to right, loops
//     included.
//   - Machine draws a state diagram and marks the state a realm is in now,
//     so a page shows where a proposal, an auction or an account stands.
//   - Tree draws a hierarchy: a site map, a DAO and its teams.
//   - Sankey draws flows: where tokens, fees or votes went, each band as
//     wide as its amount.
//   - Sequence writes a Mermaid sequence diagram, which gnoweb draws itself
//     in the page's light or dark theme. It escapes every label, so text
//     from users cannot break the diagram or show its source instead.
//
// Flow, Machine and Tree are SVG images, like Bob's charts. A node with an
// Href is listed as a link under its diagram, for drill-down pages, and
// every diagram carries a text version for screen readers.
//
//	diagram.Flow("How a claim works", []diagram.Node{
//		{ID: "click", Label: "Press Claim", Shape: diagram.Round},
//		{ID: "sign", Label: "Approve in Adena"},
//		{ID: "done", Label: "100 BRICK", Shape: diagram.Round},
//	}, []diagram.Edge{{From: "click", To: "sign"}, {From: "sign", To: "done"}}, diagram.Options{})
package diagram

import (
	"strconv"
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
	"gno.land/p/nym-bobkit001/ui/v1"
)

// Shape is how a node is drawn.
type Shape int

const (
	Box      Shape = iota // a rectangle: a step
	Round                 // a pill: a start, an end or an outcome
	Decision              // a diamond: a question, its edges the answers
)

// Node is one box of a Flow or Machine.
type Node struct {
	ID    string // unique; edges name it
	Label string // text; long labels are shortened
	Shape Shape
	Color string // "#RRGGBB"; default from the palette
	Href  string // optional; the node is listed as a link under the diagram
}

// Edge is an arrow between two nodes.
type Edge struct {
	From, To string // node IDs
	Label    string // optional text on the arrow
	Dashed   bool
}

// Direction is the way a Flow or Machine runs.
type Direction int

const (
	Down  Direction = iota // top to bottom
	Right                  // left to right
)

// Options tune a diagram. The zero value is a sensible default.
type Options struct {
	Direction Direction
	// HideText leaves out the folded text version under the diagram. The
	// image's alt text still describes it.
	HideText bool
	// LinksLabel introduces the links to nodes with an Href; default
	// "Open".
	LinksLabel string
	// Width of a Sankey chart in px; default 640, clamped to 320..1200.
	// Flowcharts, state diagrams and trees size themselves.
	Width float64
	// Suffix follows every value of a Sankey chart, e.g. " GNOT".
	Suffix string
}

// Limits keep the work and the image of one diagram bounded.
const (
	MaxNodes    = 40
	MaxEdges    = 80
	MaxTreeSize = 60
	maxLabel    = 48
	maxAlt      = 600
)

// Geometry, in px.
const (
	fontSize     = 13.0
	chipSize     = 11.0
	chipH        = 18.0
	lineGap      = 16.0
	waypoint     = 14.0
	nodeH        = 36.0
	decisionH    = 54.0
	decisionRoom = 110.0 // widest line of text in a diamond
	padX         = 14.0
	minNodeW     = 64.0
	maxNodeW     = 210.0
	layerGap     = 58.0
	orderGap     = 30.0
	margin       = 18.0
	loopGap      = 34.0
	arrowLen     = 9.0
	arrowHalf    = 5.0
	startDot     = 9.0
	currentGap   = 4.0
)

// themeStyle colors lines and arrows for the visitor's light or dark
// setting, which gnoweb's default "System" theme follows. Both colors stay
// readable on either background, in case the two settings differ; text
// that needs the page's color, such as a title, is written outside the
// image. Class t is text drawn over colored bands, with a halo in the
// page's background color so it reads on any band.
const themeStyle = `<style>.e{stroke:#6E7781}.a{fill:#6E7781}.t{fill:#24292F;stroke:#FFFFFF;stroke-width:3px;paint-order:stroke;stroke-linejoin:round}@media (prefers-color-scheme:dark){.e{stroke:#A3ACB6}.a{fill:#A3ACB6}.t{fill:#E6EDF3;stroke:#0F0F0F}}</style>`

const (
	defaultColor = svg.Teal
	stateColor   = svg.Slate
	edgeColor    = svg.Ink
	chipColor    = svg.BadgeNeutral
	labelColor   = svg.BadgeText
)

// errorBlock is what a diagram returns for input it cannot draw: a short
// note for the realm's author rather than a broken image.
func errorBlock(msg string) string {
	return ui.Alert(ui.Caution, "Diagram not drawn", msg)
}

func validColor(c string) bool {
	if len(c) != 7 || c[0] != '#' {
		return false
	}
	for i := 1; i < 7; i++ {
		ch := c[i]
		if !(ch >= '0' && ch <= '9' || ch >= 'a' && ch <= 'f' || ch >= 'A' && ch <= 'F') {
			return false
		}
	}
	return true
}

func pick(c, def string) string {
	if validColor(c) {
		return c
	}
	return def
}

// clean makes a label one short line.
func clean(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) > maxLabel {
		cut := maxLabel
		for cut > 0 && !utf8Start(s[cut]) {
			cut--
		}
		s = s[:cut] + "…"
	}
	return s
}

func utf8Start(b byte) bool { return b&0xC0 != 0x80 }

// finish wraps an image with its title, its links and its text version.
func finish(title, img string, links []string, text []string, o Options) string {
	out := "\n"
	if t := clean(title); t != "" {
		out += ui.Bold(t) + "\n\n"
	}
	out += img + "\n"
	links = unique(links)
	if len(links) > 0 {
		label := strings.TrimSpace(o.LinksLabel)
		if label == "" {
			label = "Open"
		}
		out += "\n" + ui.Text(label) + ": " + strings.Join(links, " · ") + "\n"
	}
	if !o.HideText && len(text) > 0 {
		out += "\n" + ui.Details("As text", ui.List(text...), false)
	}
	return out
}

// altJoin joins alt text parts, stopping before maxAlt bytes.
func altJoin(head string, parts []string) string {
	s := head
	for i, p := range parts {
		next := s
		if i == 0 {
			next += ": " + p
		} else {
			next += "; " + p
		}
		if len(next) > maxAlt {
			return s + "; and more"
		}
		s = next
	}
	return s
}

func itoa(i int) string { return strconv.Itoa(i) }

// unique drops repeats, keeping the first of each.
func unique(xs []string) []string {
	seen := map[string]bool{}
	var out []string
	for _, x := range xs {
		if !seen[x] {
			seen[x] = true
			out = append(out, x)
		}
	}
	return out
}
