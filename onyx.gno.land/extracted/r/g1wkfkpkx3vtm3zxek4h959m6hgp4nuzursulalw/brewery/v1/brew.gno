// Package brewery lets players brew their own Spellcask hives. It reuses the
// daily game's packages unchanged: wordlist/v1 decides which words exist and
// hive/v1 judges and scores every word, so a brewed hive plays by exactly the
// same rules as the daily puzzle.
package brewery

import (
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"

	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/hive/v1"
	"gno.land/p/g1wkfkpkx3vtm3zxek4h959m6hgp4nuzursulalw/wordlist/v1"
)

// A brew needs enough words to be worth playing, and a pangram.
const (
	minWords    = 10
	minPangrams = 1
)

var (
	brews     avl.Tree // zero-padded brew number -> *brew
	byLetters avl.Tree // center + sorted outer letters -> brew number
	lastBrew  avl.Tree // brewer address -> unix day of their last brew
)

// brew is one player-made hive. Its puzzle carries the counts Brew measured
// against the word list, so hive.Check and hive.RankOf work on it unchanged.
type brew struct {
	puzzle  hive.Puzzle // Number is the brew number
	brewer  address
	day     int      // unix day it was brewed
	tips    int64    // ugnot forwarded to the brewer
	tippers int      // tips received
	players int      // players who scored
	top     []row    // best boardSize players: score descending, then first to reach it
	found   avl.Tree // player address -> *entry
}

type row struct {
	who   address
	score int
}

// entry is one player's progress on one brew.
type entry struct {
	words string // found words, each wrapped in spaces: " gene genie "
	score int
}

// boardSize is how many places a brew's board keeps.
const boardSize = 10

func unixDay() int { return int(time.Now().Unix() / 86400) }

func brewKey(n int) string { return ufmt.Sprintf("%06d", n) }

func brewOf(n int) *brew {
	b, _ := brews.Get(brewKey(n)).(*brew)
	return b
}

// Brew publishes a new hive. Give the center letter and the six other
// letters, for example center "k" and outer "ceghin". The realm counts the
// hive's words against the Spellcask word list and refuses hives with fewer
// than 10 words or no pangram. Each player can brew one hive per day (UTC).
func Brew(cur realm, center, outer string) string {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("Brew must be signed by the brewer; calls from another realm are refused")
	}
	who := caller.Address()
	p := parseHive(center, outer)
	key := p.Letters()
	if n, ok := byLetters.Get(key).(int); ok {
		panic(ufmt.Sprintf("this hive is already brewed as #%d", n))
	}
	today := unixDay()
	if day, ok := lastBrew.Get(who.String()).(int); ok && day == today {
		panic("you already brewed a hive today; brew again tomorrow (UTC)")
	}
	survey(&p)
	if p.Words < minWords || p.Pangrams < minPangrams {
		panic(ufmt.Sprintf("this hive has %d words and %d pangrams; a brew needs at least %d words and a pangram",
			p.Words, p.Pangrams, minWords))
	}
	p.Number = brews.Size() + 1
	b := &brew{puzzle: p, brewer: who, day: today}
	brews.Set(brewKey(p.Number), b)
	byLetters.Set(key, p.Number)
	lastBrew.Set(who.String(), today)
	return ufmt.Sprintf("Brewed #%d: center %s, %d words, %d pangram%s, max score %d.",
		p.Number, strings.ToUpper(string(p.Center)), p.Words, p.Pangrams, plural(p.Pangrams), p.MaxScore)
}

// parseHive checks the letters and returns the puzzle with its outer letters
// sorted. It panics on anything that is not seven distinct letters a-z. The
// word list has no word with an "s", so "s" is refused rather than wasted.
func parseHive(center, outer string) hive.Puzzle {
	center, outer = strings.ToLower(strings.TrimSpace(center)), strings.ToLower(strings.TrimSpace(outer))
	if len(center) != 1 || len(outer) != 6 {
		panic("give one center letter and six outer letters")
	}
	all := center + outer
	var seen uint32
	for i := 0; i < len(all); i++ {
		c := all[i]
		if c < 'a' || c > 'z' {
			panic("letters must be a to z")
		}
		if c == 's' {
			panic("the word list has no words with an s, so a hive cannot use it")
		}
		bit := uint32(1) << (c - 'a')
		if seen&bit != 0 {
			panic("the seven letters must all be different")
		}
		seen |= bit
	}
	return hive.Puzzle{Center: center[0], Outer: sortLetters(outer)}
}

func sortLetters(s string) string {
	b := []byte(s)
	for i := 1; i < len(b); i++ {
		for j := i; j > 0 && b[j] < b[j-1]; j-- {
			b[j], b[j-1] = b[j-1], b[j]
		}
	}
	return string(b)
}

// survey counts p's answers in the word list, judged by hive.Check.
func survey(p *hive.Puzzle) {
	set, center := letterSet(p.Letters()), letterSet(string(p.Center))
	words, max, pangrams := 0, 0, 0
	wordlist.Each(func(w string) bool {
		if len(w) < hive.MinLen || !fits(w, set, center) {
			return false
		}
		points, pangram, err := hive.Check(*p, w)
		if err != nil {
			return false
		}
		words++
		max += points
		if pangram {
			pangrams++
		}
		return false
	})
	p.Words, p.MaxScore, p.Pangrams = words, max, pangrams
}

// letterSet has one bit per lowercase letter in s.
func letterSet(s string) uint32 {
	var set uint32
	for i := 0; i < len(s); i++ {
		set |= 1 << (s[i] - 'a')
	}
	return set
}

// fits reports whether w uses only letters in set, center among them.
// Word-list words are lowercase a-z.
func fits(w string, set, center uint32) bool {
	found := false
	for i := 0; i < len(w); i++ {
		bit := uint32(1) << (w[i] - 'a')
		if bit&set == 0 {
			return false
		}
		if bit == center {
			found = true
		}
	}
	return found
}

func (e *entry) has(w string) bool { return strings.Contains(e.words, " "+w+" ") }

func (e *entry) add(w string, points int) {
	if e.words == "" {
		e.words = " "
	}
	e.words += w + " "
	e.score += points
}

func (e *entry) count() int { return len(strings.Fields(e.words)) }

// place puts r on the board: ties keep the earlier player first.
func (b *brew) place(r row) {
	for i, old := range b.top {
		if old.who == r.who {
			b.top = append(b.top[:i], b.top[i+1:]...)
			break
		}
	}
	i := 0
	for i < len(b.top) && b.top[i].score >= r.score {
		i++
	}
	if i >= boardSize {
		return
	}
	b.top = append(b.top, row{})
	copy(b.top[i+1:], b.top[i:])
	b.top[i] = r
	if len(b.top) > boardSize {
		b.top = b.top[:boardSize]
	}
}

func plural(n int) string {
	if n == 1 {
		return ""
	}
	return "s"
}
