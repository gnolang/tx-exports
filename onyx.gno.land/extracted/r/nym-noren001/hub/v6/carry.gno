package hub

import (
	"strings"

	v4 "gno.land/r/nym-noren001/hub/v4"
	prev "gno.land/r/nym-noren001/hub/v5"
)

// A page that moves to this hub version brings what its visitors see along
// with it (DECISIONS.md ADR-40): its supporter count, its recent support and
// its ema wall. Money and goals stay on the hub where they were paid, and the
// settings come from the owner's own OpenPage call. Reactions restart: the
// earlier hubs do not say which wallet reacted, so a carried count could not
// stop the same wallet reacting twice.

// carriedWish is a wish from an earlier hub's wall, and whether it was pinned.
type carriedWish struct {
	e   emaEntry
	pin bool
}

// carryFrom fills a page that is new on this hub from hub/v5 and hub/v4.
func carryFrom(p *page) {
	owner := p.owner.String()
	p5, ok5 := prev.GetPage(owner)
	p4, ok4 := v4.GetPage(owner)
	if !ok5 && !ok4 {
		return
	}
	// Each earlier hub counted the supporters it saw; the largest of those
	// counts has nobody in it twice. New supporters add to it only when no
	// earlier hub knew them (recordSupport).
	if ok5 && p5.Supporters > p.carried {
		p.carried = p5.Supporters
	}
	if ok4 && p4.Supporters > p.carried {
		p.carried = p4.Supporters
	}
	var recents []recent
	var wishes []carriedWish
	if ok5 {
		for _, r := range p5.Recent {
			recents = append(recents, recent{fan: address(r.Fan), ugnot: r.Ugnot, msg: r.Message, at: r.Height, kind: r.Kind})
		}
		for _, e := range prev.Ema(owner, EmaChunkSize*EmaChunks) {
			if !e.Hidden {
				wishes = append(wishes, carriedWish{e: emaEntry{fan: address(e.Fan), text: e.Text, at: e.Height}, pin: e.Pinned})
			}
		}
	}
	if ok4 {
		for _, r := range p4.Recent {
			recents = append(recents, recent{fan: address(r.Fan), ugnot: r.Ugnot, msg: r.Message, at: r.Height, kind: r.Kind})
		}
		for _, e := range v4.Ema(owner, EmaChunkSize*EmaChunks) {
			if !e.Hidden {
				wishes = append(wishes, carriedWish{e: emaEntry{fan: address(e.Fan), text: e.Text, at: e.Height}, pin: e.Pinned})
			}
		}
	}
	carryRecents(p, recents)
	carryWall(p, wishes)
}

// carryRecents keeps the newest RecentSize payments, newest first. Messages
// were checked when they were first written and are kept as stored.
func carryRecents(p *page, recents []recent) {
	// Insertion sort, newest first: at most 2 × RecentSize entries.
	for i := 1; i < len(recents); i++ {
		for j := i; j > 0 && recents[j].at > recents[j-1].at; j-- {
			recents[j], recents[j-1] = recents[j-1], recents[j]
		}
	}
	if len(recents) > RecentSize {
		recents = recents[:RecentSize]
	}
	lines := make([]string, len(recents))
	for i, r := range recents {
		lines[i] = r.fan.String() + "|" + i64(r.ugnot) + "|" + i64(r.at) + "|" + r.kind + "|" + r.msg
	}
	p.recentLog = strings.Join(lines, "\n")
}

// carryWall puts the newest visible wishes on the new wall: one chunk of them
// at most, including the newest MaxPinned pinned wishes, which stay pinned.
// They are renumbered from 1, oldest first, so the owner moderates them like
// any other wish on this hub. An earlier hub lists a pinned wish twice (pinned
// and in its chunk); the pinned copy wins.
func carryWall(p *page, wishes []carriedWish) {
	// Oldest first, by height (insertion sort: at most 2 × 103 entries).
	for i := 1; i < len(wishes); i++ {
		for j := i; j > 0 && wishes[j].e.at < wishes[j-1].e.at; j-- {
			wishes[j], wishes[j-1] = wishes[j-1], wishes[j]
		}
	}
	// Drop duplicates (same wallet, height and text), keeping a pinned copy.
	var unique []carriedWish
	for _, w := range wishes {
		dup := false
		for k, u := range unique {
			if u.e.fan == w.e.fan && u.e.at == w.e.at && u.e.text == w.e.text {
				unique[k].pin = u.pin || w.pin
				dup = true
				break
			}
		}
		if !dup {
			unique = append(unique, w)
		}
	}
	// Keep the newest MaxPinned pinned ones, then fill the chunk with the newest others.
	pins := 0
	for i := len(unique) - 1; i >= 0; i-- {
		if unique[i].pin {
			pins++
			if pins > MaxPinned {
				unique[i].pin = false
			}
		}
	}
	if pins > MaxPinned {
		pins = MaxPinned
	}
	room := EmaChunkSize - pins
	var kept []carriedWish
	for i := len(unique) - 1; i >= 0; i-- {
		if unique[i].pin || room > 0 {
			if !unique[i].pin {
				room--
			}
			kept = append([]carriedWish{unique[i]}, kept...)
		}
	}
	if len(kept) == 0 {
		return
	}
	entries := make([]emaEntry, len(kept))
	var pinned []emaEntry
	for i, w := range kept {
		entries[i] = emaEntry{id: i + 1, fan: w.e.fan, text: w.e.text, at: w.e.at}
		if w.pin {
			pinned = append(pinned, entries[i])
		}
	}
	p.emaSeq = len(entries)
	setChunk(p, 0, entries)
	setPinned(p, pinned)
}

// supporterCount is what a page shows: supporters carried from earlier hubs
// plus those new on this one.
func supporterCount(p *page) int {
	return p.carried + p.supporters
}

// knownEarlier reports whether fan was already one of p's supporters on an
// earlier hub when the page opened here, and so is in the carried count.
// hub/v5 answers for hub/v4 and hub/v3 too. A fan whose first payment to an
// earlier hub came after the move is new to the count.
func knownEarlier(p *page, fan string) bool {
	count, _, first := prev.Support(p.owner.String(), fan)
	return count > 0 && first < p.openedAt
}
