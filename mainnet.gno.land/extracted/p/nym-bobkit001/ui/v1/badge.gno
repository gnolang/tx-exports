package ui

import (
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
)

// gnoweb displays every image as a block, with a thin border and a margin
// around it, so two images never share a line. Everything that should read
// as one inline row (a set of badges, a status dot and its text, an
// identicon and its address) is therefore drawn as a single image.

const (
	badgeSize = 11.0 // font size, px
	badgeH    = 20.0
	badgePad  = 8.0
	badgeGap  = 6.0
	badgeMaxW = 220.0
	rowMaxW   = 720.0
)

// BadgeSpec describes one badge of a Badges row. Value makes it a two-part
// pill (Label in gray, Value in color).
type BadgeSpec struct {
	Label string
	Value string
	Kind  Kind
}

// B is shorthand for a BadgeSpec: ui.Badges(ui.B("Live", ui.Success)).
func B(label string, kind Kind) BadgeSpec {
	return BadgeSpec{Label: label, Kind: kind}
}

// BP is shorthand for a two-part pill BadgeSpec.
func BP(label, value string, kind Kind) BadgeSpec {
	return BadgeSpec{Label: label, Value: value, Kind: kind}
}

// Badge is a small colored pill with a label, drawn as an image: "Live",
// "Beta", "3 open". The label is text.
func Badge(label string, kind Kind) string {
	return Badges(B(label, kind))
}

// Pill is a two-part badge, a gray label beside a colored value:
// Pill("status", "live", Success).
func Pill(label, value string, kind Kind) string {
	return Badges(BP(label, value, kind))
}

// Badges draws a row of badges and pills as one image, so they sit side by
// side. Badges that do not fit in 720 pixels are dropped from the end.
func Badges(specs ...BadgeSpec) string {
	type part struct {
		label, value string
		lw, vw       float64
		kind         Kind
	}
	var parts []part
	var alts []string
	x := 0.0
	for _, s := range specs {
		label := svg.Truncate(strings.TrimSpace(oneLine(s.Label)), badgeSize, badgeMaxW-2*badgePad)
		value := svg.Truncate(strings.TrimSpace(oneLine(s.Value)), badgeSize, badgeMaxW-2*badgePad)
		if label == "" {
			label, value = value, ""
		}
		if label == "" {
			continue
		}
		p := part{label: label, value: value, kind: s.Kind}
		p.lw = ceil(svg.TextWidth(label, badgeSize) + 2*badgePad)
		if value != "" {
			p.vw = ceil(svg.TextWidth(value, badgeSize) + 2*badgePad)
		}
		next := x + p.lw + p.vw
		if len(parts) > 0 {
			next += badgeGap
		}
		if next > rowMaxW {
			break
		}
		x = next
		parts = append(parts, p)
		if value != "" {
			alts = append(alts, label+": "+value)
		} else {
			alts = append(alts, label)
		}
	}
	if len(parts) == 0 {
		return ""
	}
	d := svg.New(x, badgeH)
	r := badgeH / 2
	cx := 0.0
	for i, p := range parts {
		if i > 0 {
			cx += badgeGap
		}
		if p.value == "" {
			d.Rect(cx, 0, p.lw, badgeH, r, badgeFill(p.kind))
			d.Text(cx+p.lw/2, 14, p.label, badgeSize, svg.Middle, svg.BadgeText, 600)
		} else {
			mid := cx + p.lw
			end := mid + p.vw
			d.Path("M"+svg.N(cx+r)+",0H"+svg.N(mid)+"V"+svg.N(badgeH)+"H"+svg.N(cx+r)+"A"+svg.N(r)+","+svg.N(r)+" 0 0 1 "+svg.N(cx+r)+",0Z", svg.BadgeNeutral)
			d.Path("M"+svg.N(mid)+",0H"+svg.N(end-r)+"A"+svg.N(r)+","+svg.N(r)+" 0 0 1 "+svg.N(end-r)+","+svg.N(badgeH)+"H"+svg.N(mid)+"Z", badgeFill(p.kind))
			d.Text(cx+p.lw/2, 14, p.label, badgeSize, svg.Middle, svg.BadgeText, 400)
			d.Text(mid+p.vw/2, 14, p.value, badgeSize, svg.Middle, svg.BadgeText, 600)
		}
		cx += p.lw + p.vw
	}
	return d.Image(strings.Join(alts, ", "))
}

// Status is a colored dot followed by text, drawn as one image: a compact
// live/offline marker for tables and lists.
func Status(kind Kind, text string) string {
	text = svg.Truncate(strings.TrimSpace(oneLine(text)), 13, 300)
	w := 14.0
	if text != "" {
		w += 4 + ceil(svg.TextWidth(text, 13))
	}
	d := svg.New(w, 20)
	d.Circle(5, 10, 4.5, statusColor(kind))
	d.Text(18, 14.5, text, 13, svg.Start, svg.Ink, 500)
	alt := string(kind.valid())
	if text != "" {
		alt = text
	}
	return d.Image(alt)
}

// Progress is a horizontal bar filled to value/max, with the percentage
// and an optional label drawn on it. width is in pixels (0 means 320).
func Progress(value, max float64, label string, width float64) string {
	if width <= 0 {
		width = 320
	}
	if width < 80 {
		width = 80
	}
	if width > 960 {
		width = 960
	}
	ratio := 0.0
	if max > 0 {
		ratio = value / max
	}
	if ratio < 0 {
		ratio = 0
	}
	if ratio > 1 {
		ratio = 1
	}
	pct := Percent(ratio, 0)
	if ratio > 0 && ratio < 0.01 {
		pct = "<1%"
	}
	label = strings.TrimSpace(oneLine(label))
	// The percentage always shows, so there is always a text row above the
	// bar.
	const h, top = 10.0, 18.0
	d := svg.New(width, top+h)
	if label != "" {
		d.Text(0, 12, svg.Truncate(label, 12, width-60), 12, svg.Start, svg.Ink, 600)
	}
	d.Text(width, 12, pct, 12, svg.End, svg.Ink, 600)
	d.Rect(0, top, width, h, h/2, svg.Grid, "fill-opacity", "0.25")
	if fill := width * ratio; fill > 0 {
		if fill < h {
			fill = h
		}
		d.Rect(0, top, fill, h, h/2, svg.Teal)
	}
	alt := pct
	if label != "" {
		alt = label + ": " + pct
	}
	return d.Image(alt)
}

func badgeFill(k Kind) string {
	switch k {
	case Success:
		return svg.BadgeSuccess
	case Info:
		return svg.BadgeInfo
	case Warning:
		return svg.BadgeWarning
	case Caution:
		return svg.BadgeCaution
	case Tip:
		return svg.BadgeTip
	}
	return svg.BadgeNeutral
}

func statusColor(k Kind) string {
	switch k {
	case Success:
		return svg.Green
	case Info:
		return svg.Blue
	case Warning:
		return svg.Orange
	case Caution:
		return svg.Red
	case Tip:
		return svg.Purple
	}
	return svg.Slate
}

func ceil(f float64) float64 {
	i := float64(int64(f))
	if f > i {
		return i + 1
	}
	return i
}
