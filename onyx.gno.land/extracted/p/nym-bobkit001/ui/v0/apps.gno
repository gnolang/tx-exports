package ui

import (
	"strconv"
	"strings"

	"gno.land/p/nym-bobkit001/svg/v0"
)

// ----- Records -----

// Record is one entry of a Records list: a transaction, a proposal, a
// member. Its summary line is always shown; Fields and Links fold out
// under it.
type Record struct {
	Summary string   // text, the line that says what happened ("alice sent 12 BRICK to bob")
	Kind    Kind     // sets the status icon, as in Timeline
	When    string   // text, after the summary ("2h ago", "block 1,204")
	Fields  []string // label, value pairs shown when unfolded; values are markdown
	Links   string   // markdown under the fields, e.g. Buttons or links
}

// Records is a vertical list of records, an alternative to a wide table
// that reads well on a phone: transactions, proposals, members. A record with
// Fields or Links folds open to show them; gnoweb can only show plain text
// on the folded line, so the summary is text.
func Records(records ...Record) string {
	var b strings.Builder
	for _, r := range records {
		summary := strings.TrimSpace(oneLine(r.Summary))
		if summary == "" {
			continue
		}
		if w := strings.TrimSpace(oneLine(r.When)); w != "" {
			summary += " · " + w
		}
		if len(r.Fields) == 0 && r.Links == "" {
			name, label := kindIcon(r.Kind.valid())
			b.WriteString("- " + IconLabel(name, label) + " " + Text(summary) + "\n")
			continue
		}
		if b.Len() > 0 && !strings.HasSuffix(b.String(), "\n\n") {
			b.WriteString("\n")
		}
		body := KeyValue(r.Fields...)
		if r.Links != "" {
			body += block(r.Links)
		}
		b.WriteString(Details(recordMark(r.Kind.valid())+" "+summary, body, false))
	}
	if b.Len() == 0 {
		return ""
	}
	out := b.String()
	if !strings.HasSuffix(out, "\n\n") {
		out += "\n"
	}
	return out
}

// recordMark is a text mark for a folded record's summary, which cannot
// hold an icon.
func recordMark(k Kind) string {
	switch k {
	case Success:
		return "✓"
	case Caution:
		return "✕"
	case Warning:
		return "!"
	case Info, Tip:
		return "•"
	}
	return "·"
}

// ----- Profile -----

// Profile is a person or a member: identicon, name, role, a few facts, a
// short bio and actions, in a card.
type Profile struct {
	Addr    string   // g1 address; drawn as an identicon and shown short
	Name    string   // text; the display name
	Role    string   // text, under the name ("Founding member")
	Facts   []string // label, value pairs (values are markdown)
	Bio     string   // text
	Actions []string // usually Buttons
}

// String renders the profile as a card.
func (p Profile) String() string {
	var parts []string
	head := ""
	if p.Addr != "" {
		head = Identicon(p.Addr, 56) + "\n\n"
	}
	name := strings.TrimSpace(oneLine(p.Name))
	if name == "" {
		name = ShortAddress(p.Addr)
	}
	if name != "" {
		// Bold, not a heading, so profiles stay out of the page's contents.
		head += Bold(name)
	}
	if head != "" {
		parts = append(parts, head)
	}
	sub := []string{}
	if r := Text(oneLine(p.Role)); r != "" {
		sub = append(sub, Italic(oneLine(p.Role)))
	}
	if p.Addr != "" && strings.TrimSpace(p.Name) != "" {
		sub = append(sub, Code(ShortAddress(p.Addr)))
	}
	if len(sub) > 0 {
		parts = append(parts, strings.Join(sub, " · "))
	}
	if kv := KeyValue(p.Facts...); kv != "" {
		parts = append(parts, kv)
	}
	if bio := Text(p.Bio); bio != "" {
		parts = append(parts, bio)
	}
	if a := Buttons(p.Actions...); a != "" {
		parts = append(parts, a)
	}
	return Frame(parts...)
}

// ----- Changes -----

// Change is one line of a Changes list: a setting before and after.
type Change struct {
	Field  string // text
	Before string // text; empty means the field is new
	After  string // text; empty means the field is removed
}

// Changes shows what a proposal or an upgrade would change, field by field,
// marked Added, Removed, Changed or Same, so a voter sees the effect before
// signing. All values are plain text. It is a list so that it fits a narrow
// card on a phone.
func Changes(changes ...Change) string {
	var b strings.Builder
	counts := map[string]int{}
	for _, c := range changes {
		f := strings.TrimSpace(oneLine(c.Field))
		if f == "" {
			continue
		}
		before, after := oneLine(c.Before), oneLine(c.After)
		var mark, line string
		var kind Kind
		switch {
		case before == "" && after == "":
			continue
		case before == "":
			mark, kind = "Added", Success
			line = Code(after) + " " + Italic("(new)")
		case after == "":
			mark, kind = "Removed", Caution
			line = "~~" + Code(before) + "~~ " + Italic("(removed)")
		case before == after:
			mark, kind = "Same", Note
			line = Code(after) + " " + Italic("(unchanged)")
		default:
			mark, kind = "Changed", Warning
			line = Code(before) + " → " + Code(after)
		}
		counts[mark]++
		name, _ := kindIcon(kind)
		b.WriteString("- " + IconLabel(name, mark) + " " + Bold(Text(f)) + ": " + line + "\n")
	}
	if b.Len() == 0 {
		return ""
	}
	var sum []string
	for _, m := range []string{"Changed", "Added", "Removed"} {
		if n := counts[m]; n > 0 {
			sum = append(sum, strconv.Itoa(n)+" "+strings.ToLower(m))
		}
	}
	out := b.String() + "\n"
	if len(sum) > 0 {
		out = Paragraph(strings.Join(sum, ", ")+".") + out
	}
	return out
}

// ----- Proposal -----

// Proposal is a governance proposal in one card: status, deadline and ask,
// a description, the vote split against quorum, and actions.
type Proposal struct {
	ID           string // text, e.g. "12"
	Title        string // text
	Status       string // text, e.g. "Voting", "Passed"
	Kind         Kind   // colors the status badge
	By           string // text, the author, e.g. a short address
	Ends         string // text, e.g. "in 2 days"
	Asks         string // text, e.g. "2,500 GNOT"
	Text         string // text, the description
	Yes          float64
	No           float64
	Abstain      float64
	Quorum       float64  // votes needed for the result to count; 0 hides it
	Actions      []string // usually vote Buttons
	Details      string   // markdown folded under the card, e.g. Changes(...)
	DetailsTitle string   // text, the fold's title; default "What it changes"
}

// String renders the proposal as a card.
func (p Proposal) String() string {
	var parts []string
	title := Text(oneLine(p.Title))
	if p.ID != "" {
		title = Text("#"+oneLine(p.ID)+" ") + title
	}
	if title != "" {
		parts = append(parts, "### "+title)
	}
	var badges []BadgeSpec
	if p.Status != "" {
		badges = append(badges, B(p.Status, p.Kind))
	}
	if p.By != "" {
		badges = append(badges, BP("by", p.By, Note))
	}
	if p.Ends != "" {
		badges = append(badges, BP("ends", p.Ends, Note))
	}
	if p.Asks != "" {
		badges = append(badges, BP("asks", p.Asks, Note))
	}
	if b := Badges(badges...); b != "" {
		parts = append(parts, b)
	}
	if t := Text(p.Text); t != "" {
		parts = append(parts, t)
	}
	if p.Yes+p.No+p.Abstain > 0 || p.Quorum > 0 {
		parts = append(parts, VoteBar(p.Yes, p.No, p.Abstain, p.Quorum))
	}
	if a := Buttons(p.Actions...); a != "" {
		parts = append(parts, a)
	}
	if p.Details != "" {
		t := p.DetailsTitle
		if t == "" {
			t = "What it changes"
		}
		parts = append(parts, Details(t, p.Details, false))
	}
	return Frame(parts...)
}

// VoteBar draws yes, no and abstain as one bar, with the totals and, when
// quorum is set, a marker where the quorum falls and whether it is met.
func VoteBar(yes, no, abstain, quorum float64) string {
	const w, barH = 400.0, 14.0
	if yes < 0 {
		yes = 0
	}
	if no < 0 {
		no = 0
	}
	if abstain < 0 {
		abstain = 0
	}
	total := yes + no + abstain
	scale := total
	if quorum > scale {
		scale = quorum
	}
	if scale <= 0 {
		scale = 1
	}
	d := svg.New(w, 64)
	d.Rect(0, 4, w, barH, barH/2, svg.Grid, "fill-opacity", "0.2")
	x := 0.0
	for _, s := range []struct {
		v     float64
		color string
	}{{yes, svg.Green}, {no, svg.Red}, {abstain, svg.Slate}} {
		if s.v <= 0 {
			continue
		}
		sw := w * s.v / scale
		d.Rect(x, 4, sw, barH, 0, s.color)
		x += sw
	}
	met := ""
	if quorum > 0 {
		qx := w * quorum / scale
		if qx > w-1 {
			qx = w - 1
		}
		d.Line(qx, 0, qx, barH+8, svg.Ink, 2)
		if total >= quorum {
			met = "quorum met"
		} else {
			met = "quorum not met: " + num(quorum-total) + " more needed"
		}
	}
	pct := func(v float64) string {
		if total <= 0 {
			return "0%"
		}
		return Percent(v/total, 0)
	}
	y := 40.0
	cx := 0.0
	for _, s := range []struct {
		label string
		v     float64
		color string
	}{{"Yes", yes, svg.Green}, {"No", no, svg.Red}, {"Abstain", abstain, svg.Slate}} {
		t := s.label + " " + num(s.v) + " (" + pct(s.v) + ")"
		d.Circle(cx+5, y-5, 5, s.color)
		d.Text(cx+15, y, t, 14, svg.Start, svg.Ink, 600)
		cx += 15 + ceil(svg.TextWidth(t, 14)) + 18
	}
	if met != "" {
		d.Text(0, 60, met+" (quorum "+num(quorum)+")", 13, svg.Start, svg.Ink, 400)
	}
	alt := "Yes " + num(yes) + ", no " + num(no) + ", abstain " + num(abstain)
	if met != "" {
		alt += "; " + met
	}
	return d.Image(alt)
}

func num(f float64) string {
	if f == float64(int64(f)) {
		return Number(int64(f))
	}
	return Decimal(f, 1)
}

// ----- Board -----

// Lane is one column of a Board: a title and its cards.
type Lane struct {
	Title string // text
	Cards []Card
}

// Board lays lanes side by side, like a kanban board: Open, In progress,
// Done. gnoweb stacks the lanes on a phone. Moving a card is up to your
// realm (a signed call), not drag and drop. At most four lanes.
func Board(lanes ...Lane) string {
	if len(lanes) > 4 {
		lanes = lanes[:4]
	}
	cols := make([]string, len(lanes))
	for i, l := range lanes {
		col := "#### " + Text(oneLine(l.Title)) + " " + Text("("+strconv.Itoa(len(l.Cards))+")") + "\n\n"
		if len(l.Cards) == 0 {
			col += Italic("Nothing here") + "\n\n"
		}
		// Cards link by their title; a button on each would double a
		// lane's height on a phone.
		for _, c := range l.Cards {
			col += c.render(false)
		}
		cols[i] = col
	}
	return Columns(cols...)
}

// ----- Permissions -----

// Permission is one row of a Permissions panel: who can do what, within
// what limit, and an optional action to change it.
type Permission struct {
	Who    string // markdown, usually a short link to an account
	Can    string // text, what they can do ("Change the signing page")
	Limit  string // markdown, the scope or current value ("up to 50 BRICK")
	Action string // markdown, a link such as "Revoke"
	Kind   Kind   // Warning for powers that can hurt users, Success for guarantees
}

// Permissions lists who can do what in a realm, so a user can see the
// powers before trusting it: the owner's rights, what anyone can do, what
// spenders were approved, and what nobody can do. The Kind sets the icon.
// It is a list, so it wraps on a phone.
func Permissions(perms ...Permission) string {
	var b strings.Builder
	for _, p := range perms {
		can := strings.TrimSpace(oneLine(p.Can))
		if can == "" {
			continue
		}
		name, label := kindIcon(p.Kind.valid())
		who := oneLine(p.Who)
		if who == "" {
			who = Italic("Anyone")
		}
		line := "- " + IconLabel(name, label) + " **" + who + "**: " + Text(can)
		if l := oneLine(p.Limit); l != "" {
			line += ", " + l
		}
		if a := oneLine(p.Action); a != "" {
			line += " · " + a
		}
		b.WriteString(line + "\n")
	}
	if b.Len() == 0 {
		return ""
	}
	return b.String() + "\n"
}
