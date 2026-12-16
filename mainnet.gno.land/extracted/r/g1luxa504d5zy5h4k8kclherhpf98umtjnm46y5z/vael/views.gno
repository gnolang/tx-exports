package vael

import (
	"strings"
	"time"
)

// Read-only views for the web app (query them with vm/qeval). Each returns
// JSON. Names are limited to a-z, 0-9 and '-', so nothing needs escaping.

// RealmJSON is the kingdom at a glance.
func RealmJSON() string {
	s := current()
	var b strings.Builder
	b.WriteString(`{"season":` + itoa(s.N) + `,"seasonEnds":` + itoa64(s.Ends.Unix()) +
		`,"seasonHours":` + itoa64(int64(seasonLen/time.Hour)) + `,"pot":` + itoa64(pot) +
		`,"bank":` + itoa64(bank) + `,"gateToll":` + itoa64(gateToll) + `,"libraryMin":` + itoa64(libraryMin) +
		`,"libraryMax":` + itoa64(libraryMax) + `,"nextRound":` + itoa(nextRound) + `,"rounds":` + itoa(roundsEver) +
		`,"provenWins":` + itoa(winsJudged) + `,"supply":` + itoa64(token.TotalSupply()) +
		`,"hippodrome":"` + Hippodrome + `","houses":[`)
	for h := 0; h < Houses; h++ {
		if h > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"name":"` + houseNames[h] + `","favour":` + itoa64(s.Favour[h]) + `,"members":` + itoa(s.Members[h]) +
			`,"rounds":` + itoa(houseRounds[h]) + `,"wins":` + itoa(houseWins[h]) + `,"entry":` + itoa64(entry[h]) + `}`)
	}
	b.WriteString("]}")
	return b.String()
}

// PlayerJSON is one player: house this season (-1: none), favour, seals,
// halls won, Gold and when the Mint opens for them again.
func PlayerJSON(who address) string {
	p := &Player{}
	if v, ok := get(players, who.String()); ok {
		p = v.(*Player)
	}
	s := current()
	h, _ := houseIn(s, who)
	return `{"address":"` + who.String() + `","name":"` + p.Name + `","house":` + itoa(h) +
		`,"favour":` + itoa64(favourIn(s, who)) + `,"seals":` + itoa(int(p.Seals)) + `,"hallsWon":` + itoa(int(p.HallsWon)) +
		`,"plays":` + itoa(p.Plays) + `,"wins":` + itoa(p.Wins) + `,"raced":` + btoa(p.Raced) +
		`,"gold":` + itoa64(token.BalanceOf(who)) + `,"nextClaim":` + itoa64(NextClaim(who)) + `}`
}

// RoundJSON is an open round ({"open":false} once it is finished).
func RoundJSON(id int) string {
	v, ok := get(rounds, roundKey(id))
	if !ok {
		return `{"open":false,"id":` + itoa(id) + `}`
	}
	r := v.(*Round)
	return `{"open":true,"id":` + itoa(r.ID) + `,"who":"` + r.Who.String() + `","hall":` + itoa(r.Hall) +
		`,"judged":` + btoa(r.Judged) + `,"seed":` + utoa(r.Seed) + `,"at":` + itoa64(r.At.Unix()) +
		`,"amount":` + itoa64(r.Amount) + `,"height":` + itoa64(r.Height) + `,"dice":"` + diceStr(r.Dice) + `"}`
}

// CrownJSON is a season's crowning and what who can claim from it.
func CrownJSON(n int, who address) string {
	if n < 1 || n > season {
		return `{"season":` + itoa(n) + `,"exists":false}`
	}
	s := seasonOf(n)
	sh := crownShare(s, who)
	_, claimed := get(s.claimed, who.String())
	return `{"season":` + itoa(n) + `,"exists":true,"ended":` + btoa(s.Ended) + `,"crowned":` + itoa(s.Crowned) +
		`,"pot":` + itoa64(s.Pot) + `,"favour":` + itoa64(s.Best) + `,"mine":` + itoa64(sh.favour) +
		`,"share":` + itoa64(sh.share) + `,"claimed":` + btoa(claimed) + `,"closed":` + btoa(n <= seasonsClosed) + `}`
}

// HouseName and HallName are for anyone building on the kingdom.
func HouseName(h int) string {
	checkHouse(h)
	return houseNames[h]
}

func HallName(h int) string {
	if h < 0 || h > Library {
		panic("no such hall")
	}
	return hallNames[h]
}

// Solvency proves the kingdom's books: held is the Gold this realm holds,
// owed is the season's pot, the Library's bank, open Library wagers and
// crowns still to be claimed. They are always equal.
func Solvency() (held, owed int64) {
	owed = pot + bank + openWagers
	for n := seasonsClosed + 1; n < season; n++ {
		s := seasonOf(n)
		owed += s.Pot - s.Claimed
	}
	return token.BalanceOf(self), owed
}

// HouseFavour is house h's favour this season.
func HouseFavour(h int) int64 {
	checkHouse(h)
	return current().Favour[h]
}

// FavourOf is who's favour this season.
func FavourOf(who address) int64 { return favourIn(current(), who) }

// CurrentSeason is the running season's number.
func CurrentSeason() int { return season }

// NameOf is who's name on the leaderboard ("" if none).
func NameOf(who address) string {
	if v, ok := get(players, who.String()); ok {
		return v.(*Player).Name
	}
	return ""
}

// BoardJSON is season n's leaderboard: everyone who joined a house or earned
// favour, best first (at most 200), and each house's favour and members.
func BoardJSON(n int) string {
	if n < 1 || n > season {
		return `{"season":` + itoa(n) + `,"exists":false}`
	}
	s := seasonOf(n)
	type row struct {
		who    string
		house  int
		favour int64
	}
	var rows []row
	seen := map[string]bool{}
	add := func(k string) {
		if seen[k] {
			return
		}
		seen[k] = true
		h := NoHouse
		if v, ok := get(s.joined, k); ok {
			h = v.(int)
		}
		var f int64
		if v, ok := get(s.favourOf, k); ok {
			f = v.(int64)
		}
		rows = append(rows, row{k, h, f})
	}
	s.joined.Iterate("", "", func(k string, _ any) bool { add(k); return false })
	s.favourOf.Iterate("", "", func(k string, _ any) bool { add(k); return false })
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && (rows[j].favour > rows[j-1].favour ||
			rows[j].favour == rows[j-1].favour && rows[j].who < rows[j-1].who); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) > 200 {
		rows = rows[:200]
	}
	var b strings.Builder
	b.WriteString(`{"season":` + itoa(n) + `,"exists":true,"ended":` + btoa(s.Ended) + `,"houses":[`)
	for h := 0; h < Houses; h++ {
		if h > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"id":` + itoa(h) + `,"favour":` + itoa64(s.Favour[h]) + `,"members":` + itoa(s.Members[h]) + `}`)
	}
	b.WriteString(`],"players":[`)
	for i, r := range rows {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"address":"` + r.who + `","name":"` + NameOf(address(r.who)) + `","house":` + itoa(r.house) +
			`,"favour":` + itoa64(r.favour) + `}`)
	}
	b.WriteString("]}")
	return b.String()
}
