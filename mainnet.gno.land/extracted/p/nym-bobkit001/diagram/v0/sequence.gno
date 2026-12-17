package diagram

import (
	"strings"
)

// Seq builds a Mermaid sequence diagram, which gnoweb draws itself: it
// follows the page's light or dark theme, and screen readers get its
// source. Participants are named by keys of your choosing; every label is
// escaped, so text from users cannot change the diagram.
//
//	s := diagram.Sequence("Claiming BRICK")
//	s.Actor("you", "Visitor").Participant("adena", "Adena").Participant("brick", "BRICK realm")
//	s.Call("you", "adena", "Approve Claim()")
//	s.Call("adena", "brick", "Claim")
//	s.Reply("brick", "you", "100 BRICK")
//	out := s.String()
type Seq struct {
	title  string
	ids    map[string]string // key to Mermaid id
	decl   []string          // participant lines
	lines  []string          // statements
	open   []string          // open blocks, innermost last
	number bool
	err    string
}

// Limits of a sequence diagram, within gnoweb's own.
const (
	MaxParticipants = 30
	MaxStatements   = 200
	maxSeqSource    = 15 << 10
)

// Sequence starts a sequence diagram.
func Sequence(title string) *Seq {
	return &Seq{title: clean(title), ids: map[string]string{}}
}

// Participant declares a box, in the order participants should appear.
// A key used before it is declared appears with the key as its label.
func (s *Seq) Participant(key, label string) *Seq { return s.declare("participant", key, label) }

// Actor declares a stick figure: a person.
func (s *Seq) Actor(key, label string) *Seq { return s.declare("actor", key, label) }

func (s *Seq) declare(kind, key, label string) *Seq {
	if _, ok := s.ids[key]; ok {
		s.fail("participant " + strconvQuote(key) + " is declared twice")
		return s
	}
	if label == "" {
		label = key
	}
	s.newID(key, kind+" ", label)
	return s
}

// id returns the Mermaid id for a key, adding a participant if needed.
func (s *Seq) id(key string) string {
	if id, ok := s.ids[key]; ok {
		return id
	}
	return s.newID(key, "participant ", key)
}

// newID adds a participant and returns its Mermaid id, or "" when there
// are too many.
func (s *Seq) newID(key, kind, label string) string {
	if len(s.ids) >= MaxParticipants {
		s.fail("a sequence diagram has at most " + itoa(MaxParticipants) + " participants")
		return ""
	}
	id := "p" + itoa(len(s.ids)+1)
	s.ids[key] = id
	s.decl = append(s.decl, kind+id+" as "+esc(label))
	return id
}

// Call is a request: a solid arrow.
func (s *Seq) Call(from, to, text string) *Seq { return s.message(from, "->>", to, text) }

// Reply is a response: a dashed arrow.
func (s *Seq) Reply(from, to, text string) *Seq { return s.message(from, "-->>", to, text) }

// Fail is a call that fails: a solid arrow ending in a cross.
func (s *Seq) Fail(from, to, text string) *Seq { return s.message(from, "-x", to, text) }

func (s *Seq) message(from, arrow, to, text string) *Seq {
	a, b := s.id(from), s.id(to)
	if a == "" || b == "" {
		return s
	}
	return s.add(a + arrow + b + ": " + esc(text))
}

// Note puts a note over one participant, or over the span between two.
func (s *Seq) Note(over, text string, and ...string) *Seq {
	ids := s.id(over)
	if len(and) > 0 {
		ids += "," + s.id(and[0])
	}
	if strings.HasPrefix(ids, ",") || strings.HasSuffix(ids, ",") || ids == "" {
		return s
	}
	return s.add("note over " + ids + ": " + esc(text))
}

// Loop starts a block that repeats; close it with End.
func (s *Seq) Loop(label string) *Seq { return s.block("loop", label) }

// Alt starts a block of alternatives; add others with Else, close it with
// End.
func (s *Seq) Alt(label string) *Seq { return s.block("alt", label) }

// Opt starts a block that may not happen; close it with End.
func (s *Seq) Opt(label string) *Seq { return s.block("opt", label) }

// Else starts the next alternative of the innermost Alt.
func (s *Seq) Else(label string) *Seq {
	if len(s.open) == 0 || s.open[len(s.open)-1] != "alt" {
		s.fail("Else outside an Alt")
		return s
	}
	return s.add(strings.TrimSpace("else " + esc(label)))
}

// End closes the innermost block. String closes any left open.
func (s *Seq) End() *Seq {
	if len(s.open) == 0 {
		s.fail("End without a block")
		return s
	}
	s.open = s.open[:len(s.open)-1]
	return s.add("end")
}

func (s *Seq) block(kind, label string) *Seq {
	s.open = append(s.open, kind)
	return s.add(strings.TrimSpace(kind + " " + esc(label)))
}

// Numbered numbers the messages.
func (s *Seq) Numbered() *Seq {
	s.number = true
	return s
}

func (s *Seq) add(line string) *Seq {
	if len(s.lines) >= MaxStatements {
		s.fail("a sequence diagram has at most " + itoa(MaxStatements) + " statements")
		return s
	}
	s.lines = append(s.lines, line)
	return s
}

func (s *Seq) fail(msg string) {
	if s.err == "" {
		s.err = msg
	}
}

// String returns the diagram as a Mermaid block for the page, or a note
// saying why it cannot be drawn.
func (s *Seq) String() string {
	if s.err != "" {
		return errorBlock(s.err)
	}
	if len(s.decl) == 0 {
		return errorBlock("a sequence diagram needs at least one participant")
	}
	var b strings.Builder
	b.WriteString("\n```mermaid\nsequenceDiagram\n")
	if s.title != "" {
		b.WriteString("title " + esc(s.title) + "\n")
	}
	if s.number {
		b.WriteString("autonumber\n")
	}
	for _, l := range s.decl {
		b.WriteString(l + "\n")
	}
	for _, l := range s.lines {
		b.WriteString(l + "\n")
	}
	for range s.open {
		b.WriteString("end\n")
	}
	b.WriteString("```\n")
	if b.Len() > maxSeqSource {
		return errorBlock("the sequence diagram is too long to draw")
	}
	return b.String()
}

// esc makes text safe inside a Mermaid statement: one line, and every
// character Mermaid reads as syntax written as an entity code (#59; for
// ";"), which gnoweb shows as the character.
func esc(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) > 2*maxLabel {
		s = clean(s[:2*maxLabel])
	}
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '#', ';', ':', ',', '<', '>', '%', '`', '{', '}', '"', '&', '-':
			b.WriteString("#" + itoa(int(r)) + ";")
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}
