package ui

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Icon is one of gnoweb's built-in icons, by name ("star", "wallet",
// "check-circle"; the gallery lists all of them). It takes the size and
// color of the text around it. Unknown names render nothing.
func Icon(name string) string {
	if !iconName(name) {
		return ""
	}
	return `<gno-icon name="` + name + `" />`
}

// IconLabel is an Icon that carries meaning on its own, so screen readers
// announce label for it ("Verified", "Warning").
func IconLabel(name, label string) string {
	if !iconName(name) {
		return ""
	}
	l := attrText(label)
	if l == "" {
		return Icon(name)
	}
	return `<gno-icon name="` + name + `" label="` + l + `" />`
}

func iconName(s string) bool {
	if s == "" || len(s) > 40 {
		return false
	}
	for _, r := range s {
		if !(r >= 'a' && r <= 'z') && !(r >= '0' && r <= '9') && r != '-' {
			return false
		}
	}
	return true
}

// Variant styles a button: Outline, or one of the alert kinds for color.
type Variant string

// Outline draws a button as an outline instead of a filled block.
const Outline Variant = "outline"

// Button is a link drawn as a button. The label is text. Variants combine:
// Button("Delete", href, Variant(Caution), Outline). An href that is not a
// safe link (see Link) drops the button.
func Button(label, href string, variants ...Variant) string {
	u := sanitize.URL(href)
	l := attrText(label)
	if u == "" || strings.TrimSpace(l) == "" {
		return ""
	}
	tag := `<gno-button href="` + attrURL(u) + `" label="` + l + `"`
	if v := variantList(variants); v != "" {
		tag += ` variant="` + v + `"`
	}
	return tag + " />"
}

// Buttons puts buttons on one line, in a paragraph of their own.
func Buttons(buttons ...string) string {
	var kept []string
	for _, b := range buttons {
		b = oneLine(b)
		if b != "" {
			kept = append(kept, b)
		}
	}
	if len(kept) == 0 {
		return ""
	}
	return strings.Join(kept, " ") + "\n\n"
}

func variantList(vs []Variant) string {
	seen := map[Variant]bool{}
	var out []string
	for _, v := range vs {
		switch v {
		case Outline, Variant(Note), Variant(Info), Variant(Tip), Variant(Success), Variant(Warning), Variant(Caution):
			if !seen[v] {
				seen[v] = true
				out = append(out, string(v))
			}
		}
	}
	return strings.Join(out, " ")
}

// attrURL writes a URL into a double-quoted attribute. sanitize.URL has
// already percent-encoded anything unsafe, so only quotes and angle
// brackets are left to guard.
func attrURL(u string) string {
	u = strings.ReplaceAll(u, `"`, "%22")
	u = strings.ReplaceAll(u, "<", "%3C")
	u = strings.ReplaceAll(u, ">", "%3E")
	return u
}

// Tab is one entry of a tab bar.
type Tab struct {
	Label string // text
	Href  string
	Icon  string // optional gno-icon name
}

// Tabs is a row of buttons where the active tab is filled and the others
// are outlined. active is the Href of the current tab.
func Tabs(active string, tabs ...Tab) string {
	var btns []string
	for _, t := range tabs {
		label := t.Label
		var b string
		if t.Href == active {
			b = Button(label, t.Href)
		} else {
			b = Button(label, t.Href, Outline)
		}
		if b != "" && t.Icon != "" && iconName(t.Icon) {
			b = Icon(t.Icon) + " " + b
		}
		btns = append(btns, b)
	}
	return Buttons(btns...)
}

// Crumb is one step of a breadcrumb trail.
type Crumb struct {
	Label string // text
	Href  string // empty for the current page
}

// Breadcrumb shows where a page sits: Home / Docs / Charts.
func Breadcrumb(crumbs ...Crumb) string {
	var parts []string
	for _, c := range crumbs {
		if c.Label == "" {
			continue
		}
		if c.Href == "" {
			parts = append(parts, Bold(c.Label))
		} else {
			parts = append(parts, Link(c.Label, c.Href))
		}
	}
	if len(parts) == 0 {
		return ""
	}
	return strings.Join(parts, " / ") + "\n\n"
}

// Pager links between the pages of a long list: previous and next buttons,
// and the page numbers around the current one. link returns the URL of a
// page (pages count from 1). Nothing is shown when there is one page.
func Pager(current, total int, link func(page int) string) string {
	if total <= 1 || link == nil {
		return ""
	}
	if current < 1 {
		current = 1
	}
	if current > total {
		current = total
	}
	var nums []string
	window := pageWindow(current, total)
	last := 0
	for _, p := range window {
		if last != 0 && p > last+1 {
			nums = append(nums, "…")
		}
		if p == current {
			nums = append(nums, "**"+strconv.Itoa(p)+"**")
		} else {
			nums = append(nums, Link(strconv.Itoa(p), link(p)))
		}
		last = p
	}
	var btns []string
	if current > 1 {
		btns = append(btns, Button("← Previous", link(current-1), Outline))
	}
	if current < total {
		btns = append(btns, Button("Next →", link(current+1), Outline))
	}
	out := strings.Join(nums, " · ") + "\n\n"
	if b := Buttons(btns...); b != "" {
		out += b
	}
	return out
}

// pageWindow picks the page numbers to show: the first, the last, and two
// on each side of the current page.
func pageWindow(current, total int) []int {
	var out []int
	for p := 1; p <= total; p++ {
		if p == 1 || p == total || (p >= current-2 && p <= current+2) {
			out = append(out, p)
		}
	}
	return out
}
