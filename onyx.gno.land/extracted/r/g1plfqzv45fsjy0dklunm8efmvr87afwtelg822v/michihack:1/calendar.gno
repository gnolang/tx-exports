package michihack

import (
	"chain"
	"strconv"
	"time"

	kit "gno.land/p/g1plfqzv45fsjy0dklunm8efmvr87afwtelg822v/michikit/v1"
)

// The calendar. Three hackathons repeat forever, at hours nobody can move:
//
//	daily    from 00:00 UTC, judged that evening, slots of 2 hours
//	weekly   from Monday 00:00 UTC, judged on Sunday, slots of 4 hours
//	monthly  from day 1 at 00:00 UTC, judged the last 3 days, slots of 24 hours
//
// Every format reserves three slots, enough for the two group rounds and the
// final of a full hackathon. The first half of a slot is the vote. The other
// half is for runoffs: a quarter, an eighth and an eighth.
const (
	daily = iota
	weekly
	monthly

	special = -1 // opened by the house with its own dates

	hour       = int64(3600)
	day        = 24 * hour
	mainRounds = 3
	lastCall   = hour // nobody opens an edition with less time than this to enter
)

// format holds what the house may change, always for editions not opened yet.
type format struct {
	name     string
	about    string
	slot     int64
	price    int64
	step     int64
	deposit  int64
	editions int
	last     int   // id of the newest edition, -1 before the first
	starts   int64 // when the newest edition starts
}

var formats = []*format{
	{name: "Daily", about: "The ship crashed on the litter box planet and takes off tonight. Any project, with any technology.", slot: 2 * hour, price: 1_000_000, step: 100_000, deposit: 1_000_000, last: -1},
	{name: "Weekly", about: "The yarn planet got tangled in our ship. A week to get out with a project that runs on Gno.land.", slot: 4 * hour, price: 2_000_000, step: 100_000, deposit: 2_000_000, last: -1},
	{name: "Monthly", about: "We landed on the kibble planet and nobody fits through the door anymore. A month for a big project, with any technology.", slot: day, price: 5_000_000, step: 200_000, deposit: 5_000_000, last: -1},
}

func mustFormat(kind int) *format {
	if kind < daily || kind > monthly {
		panic("the formats are 0 daily, 1 weekly and 2 monthly")
	}
	return formats[kind]
}

// period returns when the edition running at a given time starts and ends.
func period(kind int, at int64) (int64, int64) {
	midnight := at / day * day
	switch kind {
	case daily:
		return midnight, midnight + day
	case weekly:
		monday := midnight - (at/day+3)%7*day // 1 January 1970 was a Thursday
		return monday, monday + 7*day
	}
	t := time.Unix(at, 0).UTC()
	return time.Date(t.Year(), t.Month(), 1, 0, 0, 0, 0, time.UTC).Unix(),
		time.Date(t.Year(), t.Month()+1, 1, 0, 0, 0, 0, time.UTC).Unix()
}

// upcoming is the edition people can enter now: the running one, or the next
// one once entries are about to close. So there is always one to join.
func upcoming(kind int, now int64) (starts, buildEnds, ends int64) {
	judging := mainRounds * mustFormat(kind).slot
	starts, ends = period(kind, now)
	if now > ends-judging-lastCall {
		starts, ends = period(kind, ends)
	}
	return starts, ends - judging, ends
}

// Open creates the edition people can enter now and returns its id. Anyone can
// call it, because dates and prices are already decided.
func Open(cur realm, kind int) int {
	noCoins(cur)
	return openEdition(cur, kind)
}

func openEdition(cur realm, kind int) int {
	f := mustFormat(kind)
	starts, buildEnds, _ := upcoming(kind, time.Now().Unix())
	if f.starts == starts {
		panic("this edition is already open")
	}
	f.editions++
	f.starts = starts
	f.last = newHack(&hack{
		kind:      kind,
		title:     f.name + " #" + strconv.Itoa(f.editions),
		about:     f.about,
		organizer: cur.Previous().Address(),
		price:     f.price,
		step:      f.step,
		deposit:   f.deposit,
		starts:    starts,
		buildEnds: buildEnds,
		slot:      f.slot,
	})
	return f.last
}

// CreateHack lets the house run a special event, for example with a sponsor.
// Amounts are in ugnot, buildEnds is a unix time and slot a length in seconds.
func CreateHack(cur realm, title, about string, price, step, deposit, buildEnds, slot int64) int {
	mustAdmin(cur)
	mustText("title", title, 3, 60)
	mustTerms(about, price, step, deposit)
	now := time.Now().Unix()
	mustRange("time to build", buildEnds-now, 60, 90*day)
	mustRange("slot", slot, 80, 2*day)
	return newHack(&hack{
		kind:      special,
		title:     title,
		about:     about,
		organizer: cur.Previous().Address(),
		price:     price,
		step:      step,
		deposit:   deposit,
		starts:    now,
		buildEnds: buildEnds,
		slot:      slot,
	})
}

// SetTerms changes the theme and prices of the editions still to be opened.
// Dates are not a setting.
func SetTerms(cur realm, kind int, about string, price, step, deposit int64) {
	mustAdmin(cur)
	f := mustFormat(kind)
	mustTerms(about, price, step, deposit)
	f.about, f.price, f.step, f.deposit = about, price, step, deposit
}

func mustTerms(about string, price, step, deposit int64) {
	mustText("about", about, 10, 600)
	mustRange("price", price, 0, 1_000_000_000)
	mustRange("step", step, 0, 100_000_000)
	mustRange("deposit", deposit, 100_000, 1_000_000_000)
}

// GetCalendar returns, for each format, the edition people can enter now. Its
// hack is -1 until somebody opens it; Enter does that for the first buyer.
func GetCalendar() string {
	now := time.Now().Unix()
	return list(len(formats), func(_ int, add func(string)) {
		for kind, f := range formats {
			starts, buildEnds, ends := upcoming(kind, now)
			id := -1
			if f.starts == starts {
				id = f.last
			}
			add(`{"kind":` + itoa(kind) + `,"hack":` + itoa(id) + `,"about":` + kit.Quote(f.about) +
				`,"price":` + i64(f.price) + `,"step":` + i64(f.step) + `,"deposit":` + i64(f.deposit) +
				`,"starts":` + i64(starts) + `,"buildEnds":` + i64(buildEnds) + `,"ends":` + i64(ends) +
				`,"slot":` + i64(f.slot) + `}`)
		}
	})
}

func newHack(h *hack) int {
	h.id = hacks.Size()
	h.feeBps = feeBps
	h.cats, h.projects, h.sponsors, h.notes = newTree(), newTree(), newTree(), newTree()
	h.videos = newTree()
	h.champion = -1
	hacks.Set(pad(h.id), h)
	chain.Emit("HackCreated", "hack", strconv.Itoa(h.id), "kind", strconv.Itoa(h.kind))
	return h.id
}
