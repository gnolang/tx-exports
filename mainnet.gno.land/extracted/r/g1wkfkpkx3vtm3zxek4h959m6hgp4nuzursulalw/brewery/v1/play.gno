package brewery

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"
	"unicode"

	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/hive/v1"
)

// Play scores your words on a brewed hive. Give the brew number and up to 64
// words separated by spaces. Words that don't count are listed in the reply;
// if none count, the move is refused and nothing is saved. You cannot play a
// hive you brewed yourself.
func Play(cur realm, brew int, words string) string {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("Play must be signed by the player; calls from another realm are refused")
	}
	who := caller.Address()
	b := mustBrew(brew)
	if who == b.brewer {
		panic("you brewed this hive, so you already know its words")
	}
	moves := parseWords(words)

	// Work on a copy, so a move that scores nothing leaves no trace.
	var e entry
	prev, played := b.found.Get(who.String()).(*entry)
	if played {
		e = *prev
	}
	gained, scored := 0, 0
	var rejected []string
	for _, w := range moves {
		if e.has(w) {
			rejected = append(rejected, w+" was already found")
			continue
		}
		points, _, err := hive.Check(b.puzzle, w)
		if err != nil {
			rejected = append(rejected, w+" "+err.Error())
			continue
		}
		e.add(w, points)
		gained += points
		scored++
	}
	if scored == 0 {
		panic("nothing scored: " + listed(rejected, "no words given"))
	}

	b.found.Set(who.String(), &e)
	if !played {
		b.players++
	}
	b.place(row{who: who, score: e.score})

	p := b.puzzle
	msg := ufmt.Sprintf("+%d point%s for %d word%s. Brew #%d: %d of %d words, %d/%d points, %s.",
		gained, plural(gained), scored, plural(scored), p.Number, e.count(), p.Words, e.score, p.MaxScore,
		hive.RankOf(e.score, p.MaxScore).Name)
	if len(rejected) > 0 {
		msg += " Not scored: " + listed(rejected, "") + "."
	}
	return msg
}

// Tip sends the GNOT attached to this call to the brew's brewer. The realm
// forwards it at once and keeps nothing. Attach ugnot with the call, for
// example 1000000ugnot for 1 GNOT.
func Tip(cur realm, brew int) string {
	// IsUserCall, not IsUser: under MsgRun the coins never reach the realm,
	// yet OriginSend still reports them.
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("Tip must be a direct call from the tipper's wallet; scripts and realms are refused")
	}
	b := mustBrew(brew)
	if caller.Address() == b.brewer {
		panic("you cannot tip your own brew")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("attach some ugnot to tip, and nothing else")
	}
	amount := sent[0].Amount
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), b.brewer, chain.Coins{{"ugnot", amount}})
	b.tips += amount
	b.tippers++
	return ufmt.Sprintf("Sent %s GNOT to the brewer of #%d.", gnot(amount), b.puzzle.Number)
}

func mustBrew(n int) *brew {
	b := brewOf(n)
	if b == nil {
		panic(ufmt.Sprintf("there is no brew #%d", n))
	}
	return b
}

// maxWords and maxBytes cap one move, as in the daily game.
const (
	maxWords  = 64
	maxBytes  = 2048
	maxListed = 10
)

// parseWords splits a move into distinct lowercase words. Whitespace and
// punctuation separate words, exactly as in the daily game.
func parseWords(s string) []string {
	if len(s) > maxBytes {
		panic(ufmt.Sprintf("move too long: %d bytes, a move takes at most %d", len(s), maxBytes))
	}
	tokens := strings.FieldsFunc(strings.ToLower(s), isSeparator)
	if len(tokens) > maxWords {
		panic(ufmt.Sprintf("too many words: %d given, a move takes at most %d", len(tokens), maxWords))
	}
	seen := map[string]bool{}
	var words []string
	for _, w := range tokens {
		if !seen[w] {
			seen[w] = true
			words = append(words, w)
		}
	}
	return words
}

func isSeparator(r rune) bool { return unicode.IsSpace(r) || unicode.IsPunct(r) }

// listed joins refusal reasons, naming at most maxListed of them.
func listed(parts []string, empty string) string {
	if len(parts) == 0 {
		return empty
	}
	if len(parts) > maxListed {
		return strings.Join(parts[:maxListed], "; ") + ufmt.Sprintf("; and %d more", len(parts)-maxListed)
	}
	return strings.Join(parts, "; ")
}

// gnot formats ugnot as GNOT with up to six decimals.
func gnot(ugnot int64) string {
	s := ufmt.Sprintf("%d", ugnot/1_000_000)
	if frac := ugnot % 1_000_000; frac != 0 {
		digits := ufmt.Sprintf("%d", frac)
		s += "." + strings.TrimRight(strings.Repeat("0", 6-len(digits))+digits, "0")
	}
	return s
}
