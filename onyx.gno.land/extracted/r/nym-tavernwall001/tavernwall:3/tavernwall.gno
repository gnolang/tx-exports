// TavernWall is an on-chain message wall with a tip jar.
//
// Anyone can pin one note (max 280 chars) to the wall; posting again
// replaces your note. Anyone can tip another patron's note with ugnot:
// the coins sent with the Tip call are forwarded in full to the note's
// author, and the wall keeps score (per-note tips and a tipper
// leaderboard), rendered directly on gnoweb via Render.
package tavernwall

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	tavernfmt "gno.land/p/nym-tavernwall001/tavernfmt"
)

// Note is a single patron's pinned message.
type Note struct {
	Author       address
	Text         string
	Height       int64 // block height of the latest (re)post
	TipsReceived int64 // total ugnot tipped to this note
	TipCount     int   // number of tips received
}

var (
	notes     []*Note               // wall, in first-post order
	noteIndex = map[address]*Note{} // author -> their note
	lastPost  = map[address]int64{} // author -> height of last post (anti-spam)

	tipperTotals = map[address]int64{} // tipper -> total ugnot tipped
	tipperOrder  []address             // tippers, in first-tip order

	totalTips   int   // number of tips ever sent
	totalTipped int64 // total ugnot ever tipped
)

// PostNote pins the caller's note to the wall, replacing any previous
// note by the same address. Anti-spam: one post per block per address.
func PostNote(cur realm, text string) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	caller := cur.Previous().Address()

	if err := tavernfmt.ValidateNote(text); err != nil {
		panic(err)
	}

	height := runtime.ChainHeight()
	if last, ok := lastPost[caller]; ok && last >= height {
		panic("one note per block per address; wait for the next block")
	}
	lastPost[caller] = height

	text = strings.TrimSpace(text)
	if n, ok := noteIndex[caller]; ok {
		// Repost: replace text in place, keep accumulated tips.
		n.Text = text
		n.Height = height
		return
	}

	n := &Note{Author: caller, Text: text, Height: height}
	notes = append(notes, n)
	noteIndex[caller] = n
}

// Tip forwards the ugnot sent with this call to the author of the
// note pinned by `author`, and records the tip on the wall.
// Returns the tipped amount in ugnot.
func Tip(cur realm, author address) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	tipper := cur.Previous().Address()
	if tipper == author {
		panic("cannot tip your own note")
	}

	n, ok := noteIndex[author]
	if !ok {
		panic("that address has no note on the wall")
	}

	// The tip is whatever ugnot arrived with this call's envelope.
	var amount int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom == "ugnot" {
			amount += c.Amount
		}
	}
	if amount <= 0 {
		panic("tip requires sending ugnot with the call")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if b.GetCoin(realmAddr, "ugnot") < amount {
		panic("sent coins were not received by the realm")
	}
	b.SendCoins(realmAddr, author, chain.NewCoins(chain.NewCoin("ugnot", amount)))

	n.TipsReceived += amount
	n.TipCount++
	totalTips++
	totalTipped += amount

	if _, ok := tipperTotals[tipper]; !ok {
		tipperOrder = append(tipperOrder, tipper)
	}
	tipperTotals[tipper] += amount

	return amount
}

// NoteCount returns how many notes are pinned on the wall.
func NoteCount() int {
	return len(notes)
}

// GetNote returns the note pinned by author, if any.
func GetNote(author address) (*Note, bool) {
	n, ok := noteIndex[author]
	return n, ok
}

// Totals returns (number of tips, total ugnot tipped).
func Totals() (int, int64) {
	return totalTips, totalTipped
}

// TopTippers returns up to limit tipper addresses, best first.
func TopTippers(limit int) []address {
	addrs := make([]address, len(tipperOrder))
	copy(addrs, tipperOrder)
	// Insertion sort by total tipped, descending (leaderboard is small).
	for i := 1; i < len(addrs); i++ {
		for j := i; j > 0 && tipperTotals[addrs[j]] > tipperTotals[addrs[j-1]]; j-- {
			addrs[j], addrs[j-1] = addrs[j-1], addrs[j]
		}
	}
	if limit > 0 && len(addrs) > limit {
		addrs = addrs[:limit]
	}
	return addrs
}

// TipperTotal returns the total ugnot tipped by an address.
func TipperTotal(tipper address) int64 {
	return tipperTotals[tipper]
}
