package allalike

import (
	"encoding/base64"
	"net/url"
	"strconv"
	"strings"

	"gno.land/p/nym-allalike001/atlas"
	"gno.land/p/nym-allalike001/zm"
	"gno.land/p/nt/markdown/sanitize/v0"
)

// home is this realm's path on gnoweb. It is read from the chain, so the same
// source works wherever it is deployed.
var home string

func init(cur realm) {
	home = strings.TrimPrefix(cur.PkgPath(), "gno.land")
}

// pending is how many unkept moves a page plays before it suggests keeping
// them: every reload plays them all again, and the command gnoweb prints buys
// gas for about thirty. A page stops playing at mostOnPage, which keeps a
// query well inside the 3 billion gas a node allows one.
const (
	pending    = 25
	mostOnPage = 50
)

// Render serves the pages:
//
//	(empty)            the shelf
//	s/ID               a story: its map, best line and latest positions
//	p/ID               a position, playable
//	p/ID/MOVES         the same after some moves nobody has kept
//	r/STORY/OBJECT     a room and the notes in it
//	u/ADDRESS          what a player kept
//	about              how this works
func Render(path string) string {
	path, query := cut(path, "?")
	path = strings.ReplaceAll(path, "%3F", "?")
	kind, rest := cut(path, "/")
	switch kind {
	case "":
		page := 1
		if q, err := url.ParseQuery(query); err == nil && q.Get("page") != "" {
			page = number(q.Get("page"))
		}
		return renderShelf(page)
	case "s":
		return renderStory(story(number(rest)))
	case "p":
		id, moves := cut(rest, "/")
		if q, err := url.ParseQuery(query); err == nil && q.Get("do") != "" {
			moves += ";" + strings.ReplaceAll(q.Get("do"), ";", " ")
		}
		return renderPosition(position(number(id)), split(moves))
	case "r":
		s, object := cut(rest, "/")
		return renderRoom(story(number(s)), number(object))
	case "u":
		return renderPlayer(address(rest))
	case "about":
		return about
	}
	return "# Nothing here\n\n" + link("Back to the shelf", "")
}

// shelfPage is how many stories a page of the shelf shows. They are listed
// in the order they were published, so the first page stays the first page.
const shelfPage = 10

func renderShelf(page int) string {
	var b strings.Builder
	b.WriteString("# Allalike\n\n")
	b.WriteString("Text adventures that run on the chain. Type a command and this contract works out what happens next: " +
		"it contains a Z-machine, the virtual machine Infocom designed in 1979 to run Zork.\n\n")
	b.WriteString("No wallet is needed to play. Keep a position when you like where you are, and anyone can carry on from it.\n\n")
	if page < 1 || (page-1)*shelfPage >= len(stories) && page > 1 {
		panic("no such page")
	}
	from, to := (page-1)*shelfPage, page*shelfPage
	if to > len(stories) {
		to = len(stories)
	}
	for _, s := range stories[from:to] {
		b.WriteString("## " + link(s.Title, "s/"+strconv.Itoa(s.ID)) + "\n\n")
		b.WriteString(inert(s.Blurb) + "\n\n")
		b.WriteString(button("Play", "p/"+strconv.Itoa(s.root.ID), "note") + " ")
		b.WriteString(button("Map and best line", "s/"+strconv.Itoa(s.ID), "outline") + "\n\n")
		b.WriteString("By " + inert(s.Author) + ". " + plural(s.positions, "position") + " kept, " +
			plural(s.found, "room") + " found" + s.record() + ".\n\n")
	}
	if len(stories) == 0 {
		b.WriteString("The shelf is empty.\n\n")
	}
	if page > 1 {
		b.WriteString(link("Earlier", "?page="+strconv.Itoa(page-1)) + " ")
	}
	if to < len(stories) {
		b.WriteString(link("More stories", "?page="+strconv.Itoa(page+1)))
	}
	b.WriteString("\n\n")
	b.WriteString("---\n\n" + link("How this works", "about") + "\n")
	return b.String()
}

// record says how far the best line got, as the end of a sentence.
func (s *Story) record() string {
	if s.Max == 0 {
		return ""
	}
	if s.finished > 0 {
		return ", finished " + plural(s.finished, "time")
	}
	return ", best score " + strconv.Itoa(s.best.Score) + " of " + strconv.Itoa(s.Max)
}

func renderStory(s *Story) string {
	var b strings.Builder
	b.WriteString(link("Allalike", "") + "\n\n# " + inert(s.Title) + "\n\n" + inert(s.Blurb) + "\n\n")
	b.WriteString(button("Play from the start", "p/"+strconv.Itoa(s.root.ID), "note"))
	if s.best != s.root {
		b.WriteString(" " + button("Carry on the best line", "p/"+strconv.Itoa(s.best.ID), "outline"))
	}
	b.WriteString("\n\n## Map\n\n")
	b.WriteString("Drawn from every move anybody kept. " + plural(s.found, "room") + " so far; a red dot marks notes.\n\n")
	b.WriteString(picture("Map of "+s.Title, atlas.SVG(s.atlas(), s.best.Room, 0)) + "\n\n")

	if s.best != s.root {
		b.WriteString("## Best line\n\n")
		b.WriteString("**" + strconv.Itoa(s.best.Score) + " of " + strconv.Itoa(s.Max) + " points in " + plural(s.best.Turns, "move") + "**, played by")
		for i, n := range credits(s.best) {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(" " + n)
		}
		b.WriteString(".\n\n")
	}

	b.WriteString("## Latest positions\n\n")
	n := 0
	byStory.ReverseIterate(key(s.ID), key(s.ID)+"~", func(_ string, v any) bool {
		if p := v.(*Position); p.Parent != nil {
			b.WriteString("- " + p.line() + "\n")
			n++
		}
		return n == 12
	})
	if n == 0 {
		b.WriteString("Nobody has kept one yet.\n")
	}

	b.WriteString("\n## The file\n\n")
	b.WriteString("- Written by " + inert(s.Author) + "\n- Licence: " + inert(s.Licence) + "\n")
	b.WriteString("- " + strconv.Itoa(len(s.data)) + " bytes, Z-machine version " + strconv.Itoa(int(s.data[0])) + ", published by " + player(s.By, "") + "\n")
	b.WriteString("- SHA-256 `" + s.Sum + "`\n")
	return b.String()
}

// credits lists who played a line, first to last, each once.
func credits(p *Position) []string {
	var names []string
	for ; p.Parent != nil; p = p.Parent {
		n := player(p.By, p.Name)
		for i, x := range names {
			if x == n {
				names = append(names[:i], names[i+1:]...)
				break
			}
		}
		names = append([]string{n}, names...)
	}
	return names
}

// line describes a position in a list.
func (p *Position) line() string {
	s := link("#"+strconv.Itoa(p.ID), "p/"+strconv.Itoa(p.ID)) + " " + p.where() + ", move " + strconv.Itoa(p.Turns)
	if p.Story.Max > 0 {
		s += ", score " + strconv.Itoa(p.Score)
	}
	if p.Over {
		s += ", the end"
	}
	return s + ", by " + player(p.By, p.Name)
}

func (p *Position) where() string {
	if r := p.Story.room(p.Room); r != nil {
		return inert(r.Name)
	}
	return "Somewhere"
}

func renderPosition(p *Position, moves []string) string {
	s := p.Story
	self := "p/" + strconv.Itoa(p.ID)
	over, now, broke := p.Over, turn{said: p.Said, room: p.Room, score: p.Score, name: ""}, ""
	if r := s.room(p.Room); r != nil {
		now.name = r.Name
	}
	var turns []turn
	if len(moves) > mostOnPage {
		return link("Allalike", "") + "\n\n# Too far ahead\n\nA page plays at most " + strconv.Itoa(mostOnPage) +
			" moves past a kept position. " + link("Go back to the last "+strconv.Itoa(mostOnPage), "p/"+strconv.Itoa(p.ID)+"/"+
			strings.Join(moves[:mostOnPage], ";")) + " and keep them, then carry on.\n"
	}
	if len(moves) > 0 {
		m, t := play(p, moves)
		turns = t
		if len(turns) > 0 {
			now = turns[len(turns)-1]
			moves = moves[:len(turns)]
		}
		over = !waiting(m)
		if m.Status() == zm.Failed {
			broke = m.Err()
		}
	}

	var b strings.Builder
	b.WriteString(link("Allalike", "") + " / " + link(s.Title, "s/"+strconv.Itoa(s.ID)) + " / " + link("#"+strconv.Itoa(p.ID), self) + "\n\n")
	title := now.name
	if title == "" {
		title = s.Title
	}
	b.WriteString("# " + inert(title) + "\n\n")
	if s.Max > 0 {
		b.WriteString("Score **" + strconv.Itoa(now.score) + "** of " + strconv.Itoa(s.Max) + ", ")
	}
	b.WriteString("move **" + strconv.Itoa(p.Turns+len(turns)) + "**\n\n---\n\n")

	if p.Parent != nil {
		last := p.Moves[strings.LastIndex(p.Moves, ";")+1:]
		b.WriteString(typed(last))
	}
	b.WriteString(prose(p.Said))
	for _, t := range turns {
		b.WriteString(typed(t.cmd) + prose(t.said))
	}

	if broke != "" {
		b.WriteString("---\n\nThe story broke here: " + inert(broke) + "\n\n")
	} else if over {
		b.WriteString("---\n\nThe story ends here. " + link("Start again", "p/"+strconv.Itoa(s.root.ID)) + "\n\n")
	} else {
		here := self
		if len(moves) > 0 {
			here += "/" + strings.Join(moves, ";")
		}
		// gnoweb drops whatever follows a question mark in a form's path.
		b.WriteString("<gno-form path=\"" + sanitize.HTMLEscape(strings.ReplaceAll(here, "?", "%3F")) + "\">\n")
		b.WriteString("<gno-input name=\"do\" type=\"text\" placeholder=\"What now?\" required=\"true\" />\n</gno-form>\n\n")
		sep := "/"
		if len(moves) > 0 {
			sep = ";"
		}
		for _, c := range []string{"look", "inventory", "n", "s", "e", "w", "u", "d"} {
			b.WriteString("[" + c + "](" + href(here+sep+c) + ") ")
		}
		b.WriteString("\n\n")
	}

	if len(turns) > 0 {
		b.WriteString("## Keep this position\n\n")
		if len(turns) > pending {
			b.WriteString("> You are " + strconv.Itoa(len(turns)) + " moves past the last kept position. Keep this one and the page gets fast again.\n\n")
		}
		these := "this move"
		if len(turns) > 1 {
			these = "these " + strconv.Itoa(len(turns)) + " moves"
		}
		b.WriteString("One transaction plays " + these + " on chain and adds the result to the tree. " +
			link("Take back the last move", back(self, moves)) + " or " + link("all of them", self) + ".\n\n")
		b.WriteString("<gno-form exec=\"Play\">\n")
		b.WriteString("<gno-input name=\"from\" type=\"text\" value=\"" + strconv.Itoa(p.ID) + "\" placeholder=\"From position\" readonly=\"true\" />\n")
		b.WriteString("<gno-input name=\"moves\" type=\"text\" value=\"" + sanitize.HTMLEscape(strings.Join(moves, ";")) + "\" placeholder=\"Moves\" readonly=\"true\" />\n")
		b.WriteString("<gno-input name=\"name\" type=\"text\" placeholder=\"Sign it (a-z, 0-9, optional)\" />\n</gno-form>\n\n")
	}

	if r := s.room(now.room); r != nil {
		b.WriteString("## Around here\n\n" + picture("Rooms near "+r.Name, atlas.SVG(s.atlas(), r.Object, 2)) + "\n\n")
		b.WriteString(renderNotes(r))
		if len(turns) == 0 && p.Parent != nil {
			b.WriteString("<gno-form exec=\"Leave\">\n")
			b.WriteString("<gno-input name=\"at\" type=\"text\" value=\"" + strconv.Itoa(p.ID) + "\" placeholder=\"Position\" readonly=\"true\" />\n")
			b.WriteString("<gno-input name=\"text\" type=\"text\" placeholder=\"A note, in words this story knows\" />\n</gno-form>\n\n")
		}
	}

	if len(turns) == 0 {
		if p.child != nil {
			b.WriteString("## Where others went from here\n\n")
			n := 0
			for q := p.child; q != nil && n < 20; q = q.older {
				b.WriteString("- " + inert(short(q.Moves)) + ": " + q.line() + "\n")
				n++
			}
			b.WriteString("\n")
		}
		if p.Parent != nil {
			n := strings.Count(p.Moves, ";") + 1
			b.WriteString("## How it got here\n\nKept by " + player(p.By, p.Name) + " at block " + strconv.FormatInt(p.Height, 10) +
				", " + plural(n, "move") + " after " + link("#"+strconv.Itoa(p.Parent.ID), "p/"+strconv.Itoa(p.Parent.ID)) + ".\n\n" +
				"<gno-details summary=\"" + plural(n, "move") + "\">\n\n" +
				inert(strings.ReplaceAll(p.Moves, ";", ", ")) + "\n\n</gno-details>\n")
		}
	}
	return b.String()
}

func renderNotes(r *Room) string {
	if len(r.notes) == 0 {
		return ""
	}
	out := "## Scratched into the wall\n\n"
	from := 0
	if len(r.notes) > 10 {
		from = len(r.notes) - 10
	}
	for _, n := range r.notes[from:] {
		out += "- *" + inert(n.Text) + "* " + player(n.By, n.Signed) + "\n"
	}
	return out + "\n"
}

func renderRoom(s *Story, object int) string {
	r := s.room(object)
	if r == nil {
		return "# Nobody has been there\n\n" + link("Back to "+s.Title, "s/"+strconv.Itoa(s.ID))
	}
	out := link("Allalike", "") + " / " + link(s.Title, "s/"+strconv.Itoa(s.ID)) + "\n\n# " + inert(r.Name) + "\n\n"
	out += "Found by " + player(r.By, r.Signed) + " at block " + strconv.FormatInt(r.Height, 10) + ".\n\n"
	for _, e := range strings.Fields(r.Exits) {
		dir, to := cut(e, ":")
		if q := s.room(number(to)); q != nil {
			out += "- " + dir + ": " + link(q.Name, "r/"+strconv.Itoa(s.ID)+"/"+to) + "\n"
		}
	}
	return out + "\n" + renderNotes(r)
}

func renderPlayer(a address) string {
	out := link("Allalike", "") + "\n\n# " + inert(a.String()) + "\n\n"
	n := 0
	byPlayer.ReverseIterate(a.String(), a.String()+"~", func(_ string, v any) bool {
		if p := v.(*Position); p.Parent != nil {
			out += "- " + inert(p.Story.Title) + " " + p.line() + "\n"
			n++
		}
		return n == 50
	})
	if n == 0 {
		out += "No positions kept.\n"
	}
	return out
}

const about = `# How this works

**The story is data, the machine is the contract.** A story file is bytecode for the Z-machine. Each time you type a command, the contract loads the position you are in, runs the story until it asks for more, and shows what it printed. Pages do this without a transaction, so looking around is free.

**A position is kept once.** Keeping one runs the same moves in a transaction and stores the machine: a few hundred bytes, because only what changed since the story began is saved. Positions form a tree, and anybody can carry on from any of them.

**Scores cannot be claimed.** There is no function that takes a score. The machine is deterministic, down to the dice, so the moves are the proof. Install Frotz, run ` + "`dfrotz -s 1`" + ` on the same file, type the same moves, and you get the same words.

**Notes use the story's own vocabulary.** A room can hold notes, but only in words its parser understands. You can warn people about the troll. You cannot post a link.

**Nobody is in charge.** There is no owner and no way to remove a story. You can erase your own notes and forget your own positions, which returns their storage deposit.

It does not do sound, colours, graphics or timed input, and it reads versions 3, 4, 5, 7 and 8 of the format.
`

// ---- pieces of markdown

// prose turns story output into paragraphs, keeping its line breaks and the
// indentation of its lists.
func prose(s string) string {
	var b strings.Builder
	open := false
	for _, l := range strings.Split(s, "\n") {
		l = strings.TrimRight(l, " ")
		text := strings.TrimLeft(l, " ")
		if text == "" {
			if open {
				b.WriteString("\n\n")
			}
			open = false
			continue
		}
		indent := (len(l) - len(text) + 1) / 2
		if open {
			b.WriteString("  \n")
		}
		text = inert(text)
		if text[0] == '=' {
			text = "\\" + text // nor a heading made of the line above
		}
		b.WriteString(strings.Repeat("\u2003", indent) + text)
		open = true
	}
	return b.String() + "\n\n"
}

// inert escapes text that comes from a story or a player, so gnoweb shows
// it as written: no links, no emphasis, no table cells, no formulas from a
// $ and no mentions from an @.
func inert(s string) string {
	s = sanitize.InlineText(s)
	return strings.NewReplacer("|", "\\|", "$", "\\$", "@", "\\@").Replace(s)
}

func typed(cmd string) string {
	return "**\\> " + inert(cmd) + "**\n\n"
}

func link(text, path string) string {
	return "[" + inert(text) + "](" + href(path) + ")"
}

func button(label, path, variant string) string {
	return "<gno-button href=\"" + href(path) + "\" label=\"" + sanitize.HTMLEscape(label) + "\" variant=\"" + variant + "\" />"
}

func href(path string) string {
	if path == "" {
		return home
	}
	p := url.PathEscape(path)
	p = strings.ReplaceAll(p, "%2F", "/")
	p = strings.ReplaceAll(p, "$", "%24")
	p = strings.ReplaceAll(p, "(", "%28")
	return home + ":" + strings.ReplaceAll(p, ")", "%29")
}

func picture(alt, svg string) string {
	return "![" + inert(alt) + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")"
}

func player(a address, name string) string {
	label := a.String()
	if name != "" {
		label = name
	} else if len(label) > 12 {
		label = label[:6] + "…" + label[len(label)-4:]
	}
	return link(label, "u/"+a.String())
}

// back is the path with the last move taken back.
func back(self string, moves []string) string {
	if len(moves) < 2 {
		return self
	}
	return self + "/" + strings.Join(moves[:len(moves)-1], ";")
}

func short(moves string) string {
	if len(moves) > 60 {
		return "…" + moves[len(moves)-57:]
	}
	return moves
}

func plural(n int, noun string) string {
	if n == 1 {
		return "1 " + noun
	}
	return strconv.Itoa(n) + " " + noun + "s"
}

func cut(s, sep string) (string, string) {
	if i := strings.Index(s, sep); i >= 0 {
		return s[:i], s[i+len(sep):]
	}
	return s, ""
}

func number(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil {
		panic("not a number: " + strconv.Quote(s))
	}
	return n
}
