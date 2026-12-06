package undercroft

import (
	"chain/runtime"
	"strconv"
)

// player is one explorer.
type player struct {
	addr    address
	handle  string
	at      int       // room id
	inv     []stack // what they carry; a handful of entries, kept compact
	seen    []int   // visits per room id (index); grows as they explore
	found   int     // rooms visited at least once
	journal [journalLen]string
	jn      int
	scene   string // the last thing the player saw, in full
	steps   int
	joined  int64
}

func newPlayer(addr address) *player {
	return &player{
		addr:   addr,
		handle: gnomeName(addr),
		joined: runtime.ChainHeight(),
	}
}

func getPlayer(addr address) *player {
	v := players.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*player)
}

func (p *player) note(line string) {
	p.journal[p.jn%journalLen] = "`" + strconv.FormatInt(runtime.ChainHeight(), 10) + "` " + line
	p.jn++
}

// notes returns the journal, newest first.
func (p *player) notes() []string {
	var out []string
	for i := p.jn - 1; i >= 0 && i >= p.jn-journalLen; i-- {
		out = append(out, p.journal[i%journalLen])
	}
	return out
}

// stack is n of one item. Players are stored as plain slices rather than
// trees: one object per player instead of one per entry, which keeps the
// storage deposit for a new explorer small.
type stack struct {
	id string
	n  int
}

func (p *player) count(id string) int {
	for _, s := range p.inv {
		if s.id == id {
			return s.n
		}
	}
	return 0
}

func (p *player) add(id string, n int) int {
	for i, s := range p.inv {
		if s.id != id {
			continue
		}
		c := s.n + n
		if c > InventoryCap {
			c = InventoryCap
		}
		if c <= 0 {
			p.inv = append(p.inv[:i:i], p.inv[i+1:]...)
			return 0
		}
		p.inv[i].n = c
		return c
	}
	if n <= 0 {
		return 0
	}
	if n > InventoryCap {
		n = InventoryCap
	}
	p.inv = append(p.inv, stack{id: id, n: n})
	return n
}

func (p *player) visitsTo(id int) int {
	if id < len(p.seen) {
		return p.seen[id]
	}
	return 0
}

// visit counts one more visit to room id.
func (p *player) visit(id int) {
	for len(p.seen) <= id {
		p.seen = append(p.seen, 0)
	}
	if p.seen[id] == 0 {
		p.found++
	}
	p.seen[id]++
}

func (p *player) explored() int { return p.found }

// handleOf returns a display name for an address: the player's chosen
// handle, else a deterministic gnome name.
func handleOf(addr address) string {
	if p := getPlayer(addr); p != nil {
		return p.handle
	}
	return gnomeName(addr)
}

var (
	firstNames = []string{"Bramble", "Tilly", "Fennick", "Odo", "Marigold", "Pip", "Hazel", "Corwin", "Wren", "Bartle",
		"Juniper", "Nim", "Tobias", "Clover", "Ansel", "Posy", "Rook", "Elsie", "Fable", "Quill"}
	lastNames = []string{"Copperkettle", "Underbough", "Mossfoot", "Tallowick", "Brightlode", "Pebbleworth", "Ashcombe",
		"Gearwhistle", "Thimbleroot", "Lanternjaw", "Oakrind", "Saltmarsh", "Burrowell", "Flintwhisker", "Dimbledew", "Cinderhob"}
)

// gnomeName derives a stable, friendly name from an address.
func gnomeName(addr address) string {
	s := addr.String()
	var h uint32 = 2166136261
	for i := 0; i < len(s); i++ {
		h ^= uint32(s[i])
		h *= 16777619
	}
	return firstNames[h%uint32(len(firstNames))] + " " + lastNames[(h/97)%uint32(len(lastNames))]
}
