package world

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/pages/v1"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/view/v1"
)

// Two players can sign a non-aggression treaty: neither marches onto the
// other's land while it holds. The engine does not stop anyone. A march order
// onto a partner's hex breaks the treaty at once, whether or not the march
// then succeeds, and the breaker is named in public for the rest of the
// season. Orders are sealed, so a breach shows only when the turn resolves.
//
// A treaty is signed when each side has proposed it to the other. It binds
// from the turn after it was signed, so orders already sealed are not caught
// by surprise. Either side can give notice; the treaty then holds for
// noticeEpochs more turns.
//
// House bots answer offers in the crank. A bot signs at most botTreaties,
// never with a player who has broken one, and keeps its word.

const (
	noticeEpochs = 2
	botTreaties  = 2
)

func pair(p, q int) (int, int) {
	if p < q {
		return p, q
	}
	return q, p
}

// Propose offers player to a non-aggression treaty, or signs the one they
// have offered the caller. It returns what happened.
func Propose(cur realm, to int) string {
	s := live()
	p := s.member(cur.Previous().Address(), to)
	if s.treaty(p, to) >= 0 {
		panic("you already have a treaty with " + s.name(to))
	}
	if s.offered(to, p) >= 0 {
		from := s.sign(p, to)
		return "treaty with " + s.name(to) + " signed; it binds from turn " + strconv.Itoa(from)
	}
	if s.offered(p, to) >= 0 {
		panic("you have already made " + s.name(to) + " an offer")
	}
	s.offers = append(s.offers, pages.Offer{From: p, To: to})
	chain.Emit("TreatyOffered", "from", strconv.Itoa(p), "to", strconv.Itoa(to))
	if s.seats[to-1].bot() {
		return "offer sent; " + s.name(to) + " answers when the next turn is resolved"
	}
	return "offer sent; it becomes a treaty when " + s.name(to) + " proposes it to you too"
}

// Cancel withdraws the caller's offer to other, declines theirs, or gives
// notice on the treaty with them.
func Cancel(cur realm, other int) string {
	s := live()
	p := s.member(cur.Previous().Address(), other)
	if i := s.offered(p, other); i >= 0 {
		s.offers = append(s.offers[:i], s.offers[i+1:]...)
		return "offer withdrawn"
	}
	if i := s.offered(other, p); i >= 0 {
		s.offers = append(s.offers[:i], s.offers[i+1:]...)
		return "offer declined"
	}
	i := s.treaty(p, other)
	if i < 0 {
		panic("you have no treaty or offer with " + s.name(other))
	}
	if s.treaties[i].Until > 0 {
		panic("the treaty already ends after turn " + strconv.Itoa(s.treaties[i].Until))
	}
	until := s.epoch() + noticeEpochs
	s.treaties[i].Until = until
	chain.Emit("TreatyEnding", "a", strconv.Itoa(s.treaties[i].A), "b", strconv.Itoa(s.treaties[i].B), "until", strconv.Itoa(until))
	return "the treaty with " + s.name(other) + " ends after turn " + strconv.Itoa(until)
}

// member returns the caller's seat, checking that other is someone else's.
func (s *season) member(caller address, other int) int {
	p := s.seat(caller)
	if p == 0 {
		panic("join the world first")
	}
	if other < 1 || other > len(s.seats) || other == p {
		panic("no such other player")
	}
	if s.epoch() > s.turns {
		panic("the season is over")
	}
	s.seats[p-1].seen = time.Now().Unix()
	return p
}

func (s *season) treaty(p, q int) int {
	a, b := pair(p, q)
	for i, tr := range s.treaties {
		if tr.A == a && tr.B == b {
			return i
		}
	}
	return -1
}

func (s *season) offered(from, to int) int {
	for i, o := range s.offers {
		if o.From == from && o.To == to {
			return i
		}
	}
	return -1
}

// sign makes p and q partners and returns the first turn the treaty binds.
func (s *season) sign(p, q int) int {
	a, b := pair(p, q)
	from := s.epoch() + 1
	s.treaties = append(s.treaties, pages.Treaty{A: a, B: b, From: from})
	kept := s.offers[:0]
	for _, o := range s.offers {
		if !(o.From == p && o.To == q || o.From == q && o.To == p) {
			kept = append(kept, o)
		}
	}
	s.offers = kept
	chain.Emit("TreatySigned", "a", strconv.Itoa(a), "b", strconv.Itoa(b), "from", strconv.Itoa(from))
	return from
}

// partners lists the players p has a treaty with.
func (s *season) partners(p int) []int {
	var out []int
	for _, tr := range s.treaties {
		switch p {
		case tr.A:
			out = append(out, tr.B)
		case tr.B:
			out = append(out, tr.A)
		}
	}
	return out
}

// broken counts the treaties the holder of seat p has broken this season.
func (s *season) broken(p int) int {
	n := 0
	for _, br := range s.breaches {
		if br.Player == p && br.By == s.seats[p-1].owner {
			n++
		}
	}
	return n
}

// diplomacy runs as turn t begins: treaties that have run out end, house
// bots answer their offers, and march orders onto a partner's land break
// treaties.
func (s *season) diplomacy(t int, orders []engine.PlayerOrders) {
	kept := s.treaties[:0]
	for _, tr := range s.treaties {
		if tr.Until == 0 || tr.Until >= t {
			kept = append(kept, tr)
		}
	}
	s.treaties = kept

	for i := 0; i < len(s.offers); i++ {
		o := s.offers[i]
		if !s.seats[o.To-1].bot() {
			continue
		}
		if len(s.partners(o.To)) < botTreaties && s.broken(o.From) == 0 {
			s.sign(o.To, o.From)
		} else {
			s.offers = append(s.offers[:i], s.offers[i+1:]...)
			chain.Emit("TreatyDeclined", "from", strconv.Itoa(o.From), "to", strconv.Itoa(o.To))
		}
		i = -1 // sign and decline both change the list: start over
	}

	w := s.world
	for _, po := range orders {
		for _, o := range po.Orders {
			if o.Kind != engine.OrderMarch || !s.adjacent(o.Tile, o.To) || w.Tile(o.Tile).Owner != po.Player {
				continue
			}
			q := w.Tile(o.To).Owner
			if q == 0 || q == po.Player {
				continue
			}
			i := s.treaty(po.Player, q)
			if i < 0 || t < s.treaties[i].From {
				continue
			}
			s.treaties = append(s.treaties[:i], s.treaties[i+1:]...)
			s.breaches = append(s.breaches, pages.Breach{Player: po.Player, Victim: q, Turn: t, By: s.seats[po.Player-1].owner})
			chain.Emit("TreatyBroken", "player", strconv.Itoa(po.Player), "victim", strconv.Itoa(q), "turn", strconv.Itoa(t))
		}
	}
}

func (s *season) adjacent(a, b int) bool {
	n := s.world.NumTiles()
	if a < 0 || a >= n || b < 0 || b >= n {
		return false
	}
	for d := 0; d < engine.NumDirs; d++ {
		if s.world.Neighbor(a, d) == b {
			return true
		}
	}
	return false
}

// forget ends the treaties and offers of seat p, when it changes hands.
func (s *season) forget(p int) {
	kept := s.treaties[:0]
	for _, tr := range s.treaties {
		if tr.A != p && tr.B != p {
			kept = append(kept, tr)
		}
	}
	s.treaties = kept
	offers := s.offers[:0]
	for _, o := range s.offers {
		if o.From != p && o.To != p {
			offers = append(offers, o)
		}
	}
	s.offers = offers
}

// mark flags a treaty breaker next to their name.
func (s *season) mark(p int) string {
	if n := s.broken(p); n > 0 {
		return " ⚠ broke " + view.Plural(n, "treaty", "treaties")
	}
	return ""
}
