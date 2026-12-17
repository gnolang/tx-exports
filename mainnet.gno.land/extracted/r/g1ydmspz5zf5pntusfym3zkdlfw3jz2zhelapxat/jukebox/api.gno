package jukebox

import (
	"strconv"
	"strings"

	"gno.land/p/g1ydmspz5zf5pntusfym3zkdlfw3jz2zhelapxat/tune"
	"gno.land/r/sys/users"
)

// The functions in this file are read-only. Apps call them with a vm/qeval
// query, e.g. `NowJSON()`, and get JSON back.

// NowJSON returns what the jukebox is playing, the queue behind it, the
// last few plays and the newest lines of the room's log. Every play carries
// its tune, so a client can join the song mid-loop: offset = now - start.
func NowJSON() string {
	now := nowMs()
	var b strings.Builder
	b.WriteString(`{"now":`)
	b.WriteString(i64(now))
	b.WriteString(`,"price":`)
	b.WriteString(i64(QueuePrice))
	b.WriteString(`,"loops":`)
	b.WriteString(strconv.Itoa(LoopsPerPlay))
	b.WriteString(`,"playing":`)
	playing, upcoming := split(now)
	if playing == nil {
		b.WriteString("null")
	} else {
		writePlay(&b, *playing)
	}
	b.WriteString(`,"queue":[`)
	for i, p := range upcoming {
		if i > 0 {
			b.WriteString(",")
		}
		writePlay(&b, p)
	}
	b.WriteString(`],"recent":[`)
	recent := finished(now)
	n := 0
	for i := len(recent) - 1; i >= 0 && n < 10; i-- {
		if n > 0 {
			b.WriteString(",")
		}
		writePlay(&b, recent[i])
		n++
	}
	b.WriteString(`],"feed":`)
	writeFeed(&b, 12)
	b.WriteString(`}`)
	return b.String()
}

// FeedJSON returns the room's log, newest first: plays, tips, new records
// and claims, each with its dedication. limit is capped at FeedSize.
func FeedJSON(limit int) string {
	var b strings.Builder
	writeFeed(&b, limit)
	return b.String()
}

// PatronsJSON returns the regulars: the addresses that have put the most
// into the jukebox, most first. limit is capped at 50.
func PatronsJSON(limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	best := topPatrons(limit)
	var b strings.Builder
	b.WriteString(`{"total":`)
	b.WriteString(strconv.Itoa(patrons.Size()))
	b.WriteString(`,"patrons":[`)
	for i, e := range best {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"address":`)
		b.WriteString(tune.Quote(e.Addr.String()))
		b.WriteString(`,"name":`)
		b.WriteString(tune.Quote(nameOf(e.Addr)))
		writePatronFields(&b, &e.Patron)
		b.WriteString(`}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

// SongJSON returns one song with its tune, its family line up to the
// original, and its first 50 remixes. It returns "null" for an unknown id.
func SongJSON(id int) string {
	s, ok := getSong(id)
	if !ok {
		return "null"
	}
	var b strings.Builder
	writeSong(&b, s, true)
	// Close the object written by writeSong to add the family fields.
	out := strings.TrimSuffix(b.String(), "}")
	b.Reset()
	b.WriteString(out)

	b.WriteString(`,"lineage":[`)
	n := 0
	for p := s.Parent; p != 0 && n < MaxDepth; n++ {
		ps, ok := getSong(p)
		if !ok {
			break
		}
		if n > 0 {
			b.WriteString(",")
		}
		writeSong(&b, ps, false)
		p = ps.Parent
	}
	b.WriteString(`],"children":[`)
	n = 0
	children.Iterate(pad(id)+"/", pad(id)+"0", func(_ string, v any) bool {
		c, ok := getSong(v.(int))
		if !ok {
			return false
		}
		if n > 0 {
			b.WriteString(",")
		}
		writeSong(&b, c, false)
		n++
		return n >= 50
	})
	b.WriteString(`]}`)
	return b.String()
}

// SongsJSON lists songs. order is "new" (newest first), "top" (most plays)
// or "tips" (most tipped). limit is capped at 50.
func SongsJSON(order string, offset, limit int) string {
	list := listSongs(order, offset, limit)
	var b strings.Builder
	b.WriteString(`{"total":`)
	b.WriteString(strconv.Itoa(songs.Size()))
	b.WriteString(`,"songs":[`)
	for i, s := range list {
		if i > 0 {
			b.WriteString(",")
		}
		writeSong(&b, s, true)
	}
	b.WriteString(`]}`)
	return b.String()
}

// ComposerJSON returns a composer's songs, lifetime royalties and what they
// can claim now.
func ComposerJSON(addr string) string {
	a := address(addr)
	var b strings.Builder
	b.WriteString(`{"address":`)
	b.WriteString(tune.Quote(addr))
	b.WriteString(`,"name":`)
	b.WriteString(tune.Quote(nameOf(a)))
	b.WriteString(`,"claimable":`)
	b.WriteString(i64(creditOf(a)))
	b.WriteString(`,"earned":`)
	b.WriteString(i64(earnedBy(a)))
	writePatronFields(&b, patronOf(a))
	b.WriteString(`,"songs":[`)
	n := 0
	byComposer.ReverseIterate(addr+"/", addr+"0", func(_ string, v any) bool {
		s, ok := getSong(v.(int))
		if !ok {
			return false
		}
		if n > 0 {
			b.WriteString(",")
		}
		writeSong(&b, s, false)
		n++
		return n >= 100
	})
	b.WriteString(`]}`)
	return b.String()
}

// StatsJSON returns totals for the whole jukebox.
func StatsJSON() string {
	return `{"songs":` + strconv.Itoa(songs.Size()) +
		`,"paidIn":` + i64(totalIn) +
		`,"claimed":` + i64(totalClaimed) +
		`,"owed":` + i64(totalIn-totalClaimed) +
		`,"queuePrice":` + i64(QueuePrice) +
		`,"minTip":` + i64(MinTip) +
		`,"remixShare":` + i64(RemixShare) +
		`,"patrons":` + strconv.Itoa(patrons.Size()) + `}`
}

// Claimable returns the ugnot addr can claim now.
func Claimable(addr string) int64 {
	return creditOf(address(addr))
}

// split returns the play sounding at time now (nil when the jukebox is
// quiet) and the plays still to come. It reads without writing, so queries
// see the live schedule even between transactions.
func split(now int64) (*Play, []Play) {
	var playing *Play
	var upcoming []Play
	for i := range queue {
		p := queue[i]
		switch {
		case p.End <= now:
		case p.Start <= now:
			cp := p
			playing = &cp
		default:
			upcoming = append(upcoming, p)
		}
	}
	return playing, upcoming
}

// finished returns the plays that have ended by now, oldest first.
func finished(now int64) []Play {
	out := append([]Play{}, history...)
	for _, p := range queue {
		if p.End <= now {
			out = append(out, p)
		}
	}
	return out
}

func listSongs(order string, offset, limit int) []*Song {
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	if offset < 0 {
		offset = 0
	}
	if offset > 1000 {
		return nil
	}
	if order != "top" && order != "tips" {
		var out []*Song
		songs.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
			out = append(out, v.(*Song))
			return false
		})
		return out
	}
	// Keep the best offset+limit songs in order: one pass, no full sort.
	keep := offset + limit
	var best []*Song
	songs.Iterate("", "", func(_ string, v any) bool {
		s := v.(*Song)
		i := len(best)
		for i > 0 && better(order, s, best[i-1]) {
			i--
		}
		if i < keep {
			best = append(best, nil)
			copy(best[i+1:], best[i:])
			best[i] = s
			if len(best) > keep {
				best = best[:keep]
			}
		}
		return false
	})
	if offset >= len(best) {
		return nil
	}
	return best[offset:]
}

// better reports whether a ranks above b. Ties go to the older song.
func better(order string, a, b *Song) bool {
	var x, y int64
	if order == "tips" {
		x, y = a.Tips, b.Tips
	} else {
		x, y = int64(a.Plays), int64(b.Plays)
	}
	if x != y {
		return x > y
	}
	return false
}

func writePlay(b *strings.Builder, p Play) {
	s, _ := getSong(p.Song)
	b.WriteString(`{"song":`)
	b.WriteString(strconv.Itoa(p.Song))
	b.WriteString(`,"patron":`)
	b.WriteString(tune.Quote(p.Patron.String()))
	b.WriteString(`,"patronName":`)
	b.WriteString(tune.Quote(nameOf(p.Patron)))
	b.WriteString(`,"note":`)
	b.WriteString(tune.Quote(p.Note))
	b.WriteString(`,"start":`)
	b.WriteString(i64(p.Start))
	b.WriteString(`,"end":`)
	b.WriteString(i64(p.End))
	if s != nil {
		b.WriteString(`,"title":`)
		b.WriteString(tune.Quote(s.Title))
		b.WriteString(`,"composer":`)
		b.WriteString(tune.Quote(s.Composer.String()))
		b.WriteString(`,"name":`)
		b.WriteString(tune.Quote(nameOf(s.Composer)))
		b.WriteString(`,"tune":`)
		b.WriteString(s.Tune.JSON())
	}
	b.WriteString(`}`)
}

// regular is a patron with their address, for the regulars list.
type regular struct {
	Addr address
	Patron
}

// topPatrons returns the limit patrons who have put the most in, most
// first, in one pass. Ties go to the earlier address.
func topPatrons(limit int) []regular {
	var best []regular
	patrons.Iterate("", "", func(k string, v any) bool {
		p := v.(*Patron)
		i := len(best)
		for i > 0 && p.Spent > best[i-1].Spent {
			i--
		}
		if i < limit {
			best = append(best, regular{})
			copy(best[i+1:], best[i:])
			best[i] = regular{Addr: address(k), Patron: *p}
			if len(best) > limit {
				best = best[:limit]
			}
		}
		return false
	})
	return best
}

// writeFeed writes up to limit lines of the room's log as a JSON array,
// newest first.
func writeFeed(b *strings.Builder, limit int) {
	if limit <= 0 || limit > FeedSize {
		limit = FeedSize
	}
	b.WriteString(`[`)
	n := 0
	for i := len(feed) - 1; i >= 0 && n < limit; i-- {
		e := feed[i]
		if n > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"kind":`)
		b.WriteString(tune.Quote(e.Kind))
		b.WriteString(`,"song":`)
		b.WriteString(strconv.Itoa(e.Song))
		if s, ok := getSong(e.Song); ok {
			b.WriteString(`,"title":`)
			b.WriteString(tune.Quote(s.Title))
			b.WriteString(`,"key":`)
			b.WriteString(strconv.Itoa(s.Tune.Key))
			b.WriteString(`,"depth":`)
			b.WriteString(strconv.Itoa(s.Depth))
		}
		b.WriteString(`,"who":`)
		b.WriteString(tune.Quote(e.Who.String()))
		b.WriteString(`,"name":`)
		b.WriteString(tune.Quote(nameOf(e.Who)))
		b.WriteString(`,"amount":`)
		b.WriteString(i64(e.Amount))
		b.WriteString(`,"note":`)
		b.WriteString(tune.Quote(e.Note))
		b.WriteString(`,"at":`)
		b.WriteString(i64(e.At))
		b.WriteString(`}`)
		n++
	}
	b.WriteString(`]`)
}

// writePatronFields adds what an address has paid in to an open object.
func writePatronFields(b *strings.Builder, p *Patron) {
	if p == nil {
		p = &Patron{}
	}
	b.WriteString(`,"played":`)
	b.WriteString(strconv.Itoa(p.Plays))
	b.WriteString(`,"tipped":`)
	b.WriteString(strconv.Itoa(p.Tips))
	b.WriteString(`,"spent":`)
	b.WriteString(i64(p.Spent))
	b.WriteString(`,"last":`)
	b.WriteString(i64(p.Last))
}

func writeSong(b *strings.Builder, s *Song, withTune bool) {
	b.WriteString(`{"id":`)
	b.WriteString(strconv.Itoa(s.ID))
	b.WriteString(`,"title":`)
	b.WriteString(tune.Quote(s.Title))
	b.WriteString(`,"composer":`)
	b.WriteString(tune.Quote(s.Composer.String()))
	b.WriteString(`,"name":`)
	b.WriteString(tune.Quote(nameOf(s.Composer)))
	b.WriteString(`,"parent":`)
	b.WriteString(strconv.Itoa(s.Parent))
	b.WriteString(`,"root":`)
	b.WriteString(strconv.Itoa(s.Root))
	b.WriteString(`,"depth":`)
	b.WriteString(strconv.Itoa(s.Depth))
	b.WriteString(`,"created":`)
	b.WriteString(i64(s.Created))
	b.WriteString(`,"plays":`)
	b.WriteString(strconv.Itoa(s.Plays))
	b.WriteString(`,"tips":`)
	b.WriteString(i64(s.Tips))
	b.WriteString(`,"revenue":`)
	b.WriteString(i64(s.Revenue))
	b.WriteString(`,"upstream":`)
	b.WriteString(i64(s.Upstream))
	b.WriteString(`,"remixes":`)
	b.WriteString(strconv.Itoa(s.Remixes))
	b.WriteString(`,"bpm":`)
	b.WriteString(strconv.Itoa(s.Tune.BPM))
	b.WriteString(`,"key":`)
	b.WriteString(tune.Quote(tune.KeyName(s.Tune.Key)))
	b.WriteString(`,"scale":`)
	b.WriteString(tune.Quote(s.Tune.Scale))
	if withTune {
		b.WriteString(`,"tune":`)
		b.WriteString(s.Tune.JSON())
	}
	b.WriteString(`}`)
}

// nameOf returns the composer's registered gno.land name, or "".
func nameOf(a address) string {
	u := users.ResolveAddress(a)
	if u.IsDeleted() {
		return ""
	}
	return u.Name()
}

func i64(v int64) string { return strconv.FormatInt(v, 10) }
