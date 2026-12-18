package world

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/engine/v2"
	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/pages/v1"
)

// When a season ends the realm keeps its final world and who held each seat,
// and gives badges. A badge is soulbound: it is stored under the player's
// address, and no function moves or removes it.

// podium is how many places earn a badge. If no person reaches it, the
// best-placed person still gets one.
const podium = 3

var badges []pages.Badge

// award gives the badges of a finished season.
func (s *season) award() {
	given := false
	for i, p := range pages.Ranking(s.world) {
		owner := s.seats[p-1].owner
		if owner == "" {
			continue
		}
		if i >= podium && given {
			return
		}
		badges = append(badges, pages.Badge{Owner: owner, Season: s.number, Rank: i + 1, Score: s.world.Player(p).Score})
		chain.Emit("BadgeAwarded", "season", strconv.Itoa(s.number), "owner", owner.String(), "rank", strconv.Itoa(i+1))
		given = true
		if i >= podium {
			return
		}
	}
}

func badgesOf(a address) []pages.Badge {
	var out []pages.Badge
	for _, bg := range badges {
		if bg.Owner == a {
			out = append(out, bg)
		}
	}
	return out
}

// owners lists who held each seat, "" for a house bot, in the form kept with
// a result.
func (s *season) owners() string {
	held := make([]string, len(s.seats))
	for i, st := range s.seats {
		held[i] = st.owner.String()
	}
	return strings.Join(held, ",")
}

func seasonPage(number int) string {
	for _, r := range past {
		if r.number != number {
			continue
		}
		w, err := engine.Load([]byte(r.final), rules)
		if err != nil {
			panic(err.Error())
		}
		var held []address
		for _, a := range strings.Split(r.owners, ",") {
			held = append(held, address(a))
		}
		return pages.Season(webPath, number, r.turns, r.players, r.hash, w, held, badges)
	}
	return "# Season " + strconv.Itoa(number) + "\n\nThis season is not in the history: it is still running, or no turn of it was resolved.\n"
}

// Badges lists the badges of an address as JSON: [[season,rank,score]].
func Badges(addr string) string {
	var parts []string
	for _, bg := range badgesOf(address(addr)) {
		parts = append(parts, ints(bg.Season, bg.Rank, bg.Score))
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// History lists the finished seasons as JSON, newest first.
func History() string {
	var parts []string
	for i := len(past) - 1; i >= 0; i-- {
		r := past[i]
		parts = append(parts, `{"season":`+strconv.Itoa(r.number)+`,"turns":`+strconv.Itoa(r.turns)+`,"players":`+strconv.Itoa(r.players)+
			`,"winner":"`+r.winner.String()+`","leader":`+strconv.Quote(r.leader)+`,"score":`+strconv.Itoa(r.score)+`,"hash":"`+r.hash+`"}`)
	}
	return "[" + strings.Join(parts, ",") + "]"
}
