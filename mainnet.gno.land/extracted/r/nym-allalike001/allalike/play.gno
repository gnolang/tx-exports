package allalike

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nym-allalike001/atlas"
	"gno.land/p/nym-allalike001/zm"
)

// turn is one command and what came of it.
type turn struct {
	cmd   string
	said  string
	room  int
	name  string // of the room
	score int
}

// play runs commands from p in a fresh machine. It changes nothing, so pages
// use it as freely as transactions do. It stops early if the story ends.
func play(p *Position, commands []string) (*zm.Machine, []turn) {
	m, err := zm.New(p.Story.data, seed)
	if err != nil {
		panic(err.Error())
	}
	if err := m.Restore(p.save); err != nil {
		panic(err.Error())
	}
	var turns []turn
	for _, c := range commands {
		if !waiting(m) {
			break
		}
		typed := c
		if c == "_" {
			typed = ""
		}
		if m.Status() == zm.NeedLine {
			m.Line(typed)
		} else if typed == "" {
			m.Key(13)
		} else {
			m.Key(int(typed[0]))
		}
		m.Run(zm.Turn)
		turns = append(turns, observe(m, p.Story, c))
		if m.Status() == zm.Failed || m.Status() == zm.Budget {
			break
		}
	}
	return m, turns
}

func waiting(m *zm.Machine) bool {
	return m.Status() == zm.NeedLine || m.Status() == zm.NeedChar
}

// observe reads what the status line would show.
func observe(m *zm.Machine, s *Story, cmd string) turn {
	t := turn{cmd: cmd, said: strings.TrimRight(m.Output(), " \n>")}
	t.room, t.name = whereabouts(m)
	if s.Max > 0 {
		t.score = zm.Signed(m.Global(1))
	}
	return t
}

// whereabouts returns the location object and its name. A story that does not
// keep them where Infocom and Inform do yields nonsense or an illegal read;
// both count as nowhere.
func whereabouts(m *zm.Machine) (room int, name string) {
	defer func() {
		if recover() != nil {
			room, name = 0, ""
		}
	}()
	room = m.Global(0)
	name = m.ObjectName(room)
	if name == "" || len(name) > 60 || clean(name, 60) != name {
		return 0, ""
	}
	return room, name
}

// visit puts the room a turn ended in on the map, and the exit taken if the
// command was a direction. here is the room before and moves along.
func (s *Story) visit(here *int, t turn, by address, name string) {
	if t.room == 0 {
		return
	}
	if s.room(t.room) == nil {
		rooms.Set(key(s.ID)+key(t.room), &Room{Object: t.room, Name: t.name, By: by, Signed: name, Height: runtime.ChainHeight()})
		s.found++
	}
	if here == nil {
		return
	}
	from := *here
	*here = t.room
	if d := atlas.Direction(t.cmd); d >= 0 && from != t.room {
		if r := s.room(from); r != nil {
			exit := atlas.Names[d] + ":"
			if !strings.Contains(" "+r.Exits, " "+exit) {
				r.Exits = strings.TrimLeft(r.Exits+" "+exit+strconv.Itoa(t.room), " ")
			}
		}
	}
}

func (s *Story) room(object int) *Room {
	v := rooms.Get(key(s.ID) + key(object))
	if v == nil {
		return nil
	}
	return v.(*Room)
}

// eachRoom calls f for the room the story starts in, then for the others by
// object number.
func (s *Story) eachRoom(f func(*Room)) {
	first := s.room(s.root.Room)
	if first != nil {
		f(first)
	}
	rooms.Iterate(key(s.ID), key(s.ID+1), func(_ string, v any) bool {
		if r := v.(*Room); r != first {
			f(r)
		}
		return false
	})
}

// atlas returns what the story's map is drawn from.
func (s *Story) atlas() []atlas.Room {
	var list []atlas.Room
	s.eachRoom(func(r *Room) {
		a := atlas.Room{ID: r.Object, Name: r.Name, Marks: len(r.notes)}
		for _, e := range strings.Fields(r.Exits) {
			dir, to := cut(e, ":")
			a.Exits = append(a.Exits, atlas.Exit{Dir: atlas.Direction(dir), To: number(to)})
		}
		list = append(list, a)
	})
	return list
}

// split cuts a list of moves into commands and checks them.
func split(moves string) []string {
	var list []string
	for _, c := range strings.Split(moves, ";") {
		c = strings.TrimSpace(c)
		if c == "" {
			continue
		}
		if len(c) > maxMove {
			panic("a command is at most " + strconv.Itoa(maxMove) + " letters")
		}
		for i := 0; i < len(c); i++ {
			if c[i] < 32 || c[i] > 126 {
				panic("a command is plain ASCII")
			}
		}
		list = append(list, c)
	}
	if len(list) > maxTurns {
		panic("at most " + strconv.Itoa(maxTurns) + " moves at a time")
	}
	return list
}

// unknown returns the first word of text that s cannot read, or "".
//
// A dictionary keeps only the first six or nine letters of a word, so the
// parser takes "lanternxyz" for "lantern" and so would this check. Words are
// therefore kept to letters, digits, an apostrophe or a hyphen, and twelve
// characters: whatever follows a known stem cannot spell a link.
func unknown(s *Story, text string) string {
	m, err := zm.New(s.data, seed)
	if err != nil {
		panic(err.Error())
	}
	for _, w := range strings.Fields(text) {
		if len(w) > 12 || !plain(w) || !m.Knows(w) {
			return w
		}
	}
	return ""
}

// plain reports whether w is made of a-z, 0-9, ' and -.
func plain(w string) bool {
	for i := 0; i < len(w); i++ {
		c := w[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '\'' || c == '-') {
			return false
		}
	}
	return w != ""
}

// signature checks the name a player signs with.
func signature(name string) string {
	if len(name) > 20 {
		panic("a name is at most 20 letters")
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' && i > 0) {
			panic("a name is made of a-z, 0-9 and -")
		}
	}
	return name
}

// clean keeps printable characters, on one line.
func clean(s string, most int) string {
	s = strings.Join(strings.Fields(s), " ")
	if len(s) > most {
		panic("at most " + strconv.Itoa(most) + " letters: " + strconv.Quote(s[:20]))
	}
	for _, r := range s {
		if r < 32 || r == 127 || r > 0x24f {
			panic("unprintable character in " + strconv.Quote(s))
		}
	}
	return s
}
