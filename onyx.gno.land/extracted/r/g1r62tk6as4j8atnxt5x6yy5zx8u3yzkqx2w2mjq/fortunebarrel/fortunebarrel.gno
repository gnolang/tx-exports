// Package fortunebarrel is the Fortune Barrel: a tavern luck barrel that
// lives on Gno.land. Anyone can call Draw() to pull a fortune out of the
// barrel; every draw is written into a public on-chain ledger, and Render()
// serves the barrel's gnoweb page with the latest draws and a luck tally.
package fortunebarrel

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// maxLedger caps how many recent draws are kept in the public ledger.
const maxLedger = 50

// fortunes is the fixed list of fortunes written on the barrel's slips.
// There are exactly 24; the test suite guards this count.
var fortunes = []string{
	"A full mug finds the hand that shares it.",
	"The road you sweep today is the road you dance on tomorrow.",
	"Beware the third door: it opens onto the same room, but kinder.",
	"A small key, honestly kept, opens a large gate.",
	"Your next trade is fair if both sides leave smiling.",
	"The barrel is deepest where the laughter is loudest.",
	"Plant the seed before you price the harvest.",
	"A gnome's promise is short, and kept shorter.",
	"Gold hides in the chore nobody wanted.",
	"The map is wrong; the innkeeper is right. Ask the innkeeper.",
	"Sing first, count coins later.",
	"A cracked bell still rings true at dawn.",
	"Leave the last slice for the traveller you have not met yet.",
	"The cellar remembers every vintage; so will your friends.",
	"Two stools, one story: sit, and it begins.",
	"A tidy ledger makes for a merry tavern.",
	"The shortest shortcut is a friend who knows the swamp.",
	"Rain on market day waters the clever garden.",
	"Your luck turns when you mend someone else's roof.",
	"A warm hearth outearns a cold vault.",
	"The quiet barrel rolls furthest.",
	"Ask the oldest gnome; then do half of what she said, twice.",
	"Tomorrow's feast is seasoned by today's patience.",
	"The last drop in the barrel is reserved for the brave.",
}

// draw is one entry in the public ledger.
type draw struct {
	caller  address
	fortune int // index into fortunes
	height  int64
}

var (
	ledger     []draw          // recent draws, oldest first, capped at maxLedger
	totalDraws int             // all draws ever made
	counts     []int           // per-fortune draw counts, parallel to fortunes
	drawers    []address       // unique callers, in first-draw order
	drawCounts map[address]int // per-caller draw counts
)

func init() {
	counts = make([]int, len(fortunes))
	drawCounts = make(map[address]int)
}

// Draw pulls a fortune out of the barrel for the caller and records it in
// the public ledger. It returns the fortune written on the slip.
func Draw(cur realm) string {
	caller := cur.Previous().Address()
	height := runtime.ChainHeight()
	idx := pickFortune(caller, height)
	recordDraw(caller, idx, height)
	return fortunes[idx]
}

// pickFortune chooses a fortune index for a caller at a block height.
// The choice mixes the caller address and the block height with an
// FNV-1a style hash, so the same caller at the same height always draws
// the same fortune, but neither callers nor heights map trivially onto
// outcomes.
func pickFortune(caller address, height int64) int {
	s := string(caller)
	var h uint64 = 1469598103934665603 // FNV offset basis
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211 // FNV prime
	}
	h ^= uint64(height) + 0x9e3779b97f4a7c15
	h *= 1099511628211
	h ^= h >> 29
	return int(h % uint64(len(fortunes)))
}

// recordDraw writes one draw into the ledger and the tallies.
func recordDraw(caller address, idx int, height int64) {
	totalDraws++
	counts[idx]++
	if drawCounts[caller] == 0 {
		drawers = append(drawers, caller)
	}
	drawCounts[caller]++
	ledger = append(ledger, draw{caller: caller, fortune: idx, height: height})
	if len(ledger) > maxLedger {
		ledger = ledger[len(ledger)-maxLedger:]
	}
}

// rarestFortune returns the index of the least-drawn fortune among those
// drawn at least once, or -1 if nothing has been drawn yet.
func rarestFortune() int {
	best := -1
	for i, c := range counts {
		if c > 0 && (best == -1 || c < counts[best]) {
			best = i
		}
	}
	return best
}

// luckiestPatrons returns up to n callers with the most draws, most draws
// first. Ties keep first-draw order (the order of the drawers slice), so
// the result is deterministic.
func luckiestPatrons(n int) []address {
	sorted := make([]address, len(drawers))
	copy(sorted, drawers)
	// Insertion sort, descending by draw count; the slices involved are
	// small (one entry per unique patron).
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && drawCounts[sorted[j]] > drawCounts[sorted[j-1]]; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	if len(sorted) > n {
		sorted = sorted[:n]
	}
	return sorted
}

// Render serves the barrel's gnoweb page: the latest draws from the
// public ledger, the per-fortune tally, and the luckiest patrons.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# The Fortune Barrel\n\n")
	b.WriteString("A tavern luck barrel, kept on-chain. Call **Draw()** and pull a fortune; ")
	b.WriteString("every draw is written into the public ledger below.\n\n")
	b.WriteString("**Total draws so far:** " + strconv.Itoa(totalDraws) + "\n\n")

	b.WriteString("## Latest draws\n\n")
	if len(ledger) == 0 {
		b.WriteString("The barrel is untouched. Nobody has drawn a fortune yet.\n\n")
	} else {
		shown := 0
		for i := len(ledger) - 1; i >= 0 && shown < 10; i-- {
			d := ledger[i]
			b.WriteString("- `" + string(d.caller) + "` drew \"" + fortunes[d.fortune] +
				"\" at block " + strconv.FormatInt(d.height, 10) + "\n")
			shown++
		}
		b.WriteString("\n")
	}

	b.WriteString("## Fortune tally\n\n")
	if totalDraws == 0 {
		b.WriteString("No fortunes drawn yet.\n\n")
	} else {
		for i, f := range fortunes {
			if counts[i] > 0 {
				b.WriteString("- \"" + f + "\" — " + strconv.Itoa(counts[i]) + "\n")
			}
		}
		b.WriteString("\n")
		if r := rarestFortune(); r >= 0 {
			b.WriteString("Rarest fortune drawn: \"" + fortunes[r] + "\" (" +
				strconv.Itoa(counts[r]) + " so far).\n\n")
		}
	}

	b.WriteString("## Luckiest patrons\n\n")
	if len(drawers) == 0 {
		b.WriteString("No patrons yet. The first draw is waiting.\n")
	} else {
		for _, p := range luckiestPatrons(5) {
			b.WriteString("- `" + string(p) + "` — " + strconv.Itoa(drawCounts[p]) + " draws\n")
		}
	}
	return b.String()
}
