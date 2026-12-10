package sealed

import (
	"crypto/sha256"
	"encoding/hex"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Sealed daily word. The answer is NOT in the source or in state while the day is open.
// The keeper commits sha256(word + ":" + salt) for a day. Players submit up to 6 guesses.
// After the day ends the keeper reveals word+salt, the realm verifies the hash, scores every
// guess for that day and updates streaks. Nobody (including the keeper) can change the answer
// after committing, and nobody can read it before the reveal.

const MaxAttempts = 6

var keeper string

type Entry struct {
	Guesses []string
	Scored  []string
	Solved  bool
}

type Player struct {
	Wins, Streak int
	LastWin      int64
}

var commits = map[int64]string{}
var answers = map[int64]string{}
var entries = map[int64]map[string]*Entry{}
var players = map[string]*Player{}
var order []string

func init() { keeper = unsafe.OriginCaller().String() }

func Today() int64 { return time.Now().Unix() / 86400 }

func isLower5(w string) bool {
	if len(w) != 5 {
		return false
	}
	for i := 0; i < 5; i++ {
		if w[i] < 'a' || w[i] > 'z' {
			return false
		}
	}
	return true
}

func hashOf(word, salt string) string {
	h := sha256.Sum256([]byte(word + ":" + salt))
	return hex.EncodeToString(h[:])
}

// Commit seals the answer hash for a day (keeper only, must be today or later, once).
func Commit(cur realm, day int64, hash string) {
	if unsafe.OriginCaller().String() != keeper {
		panic("keeper only")
	}
	if day < Today() {
		panic("day already over")
	}
	if _, ok := commits[day]; ok {
		panic("already committed")
	}
	commits[day] = hash
}

// Guess records a guess for today. The result appears after the keeper reveals the day.
func Guess(cur realm, word string) {
	word = strings.ToLower(word)
	if !isLower5(word) {
		panic("guess must be 5 letters a-z")
	}
	d := Today()
	if _, ok := commits[d]; !ok {
		panic("no sealed word for today yet")
	}
	if _, done := answers[d]; done {
		panic("day already revealed")
	}
	addr := unsafe.OriginCaller().String()
	m, ok := entries[d]
	if !ok {
		m = map[string]*Entry{}
		entries[d] = m
	}
	e, ok := m[addr]
	if !ok {
		e = &Entry{}
		m[addr] = e
	}
	if len(e.Guesses) >= MaxAttempts {
		panic("no attempts left today")
	}
	e.Guesses = append(e.Guesses, word)
}

// Reveal opens a sealed day (keeper only, after the day ended), checks the hash, scores all guesses.
func Reveal(cur realm, day int64, word, salt string) {
	if unsafe.OriginCaller().String() != keeper {
		panic("keeper only")
	}
	if day >= Today() {
		panic("day not over")
	}
	c, ok := commits[day]
	if !ok {
		panic("nothing committed")
	}
	if _, done := answers[day]; done {
		panic("already revealed")
	}
	if hashOf(word, salt) != c {
		panic("hash mismatch")
	}
	answers[day] = word
	for addr, e := range entries[day] {
		for _, g := range e.Guesses {
			p := Score(g, word)
			e.Scored = append(e.Scored, p)
			if p == "GGGGG" {
				e.Solved = true
				break
			}
		}
		pl, ok := players[addr]
		if !ok {
			pl = &Player{}
			players[addr] = pl
			order = append(order, addr)
		}
		if e.Solved {
			pl.Wins++
			if pl.LastWin == day-1 {
				pl.Streak++
			} else {
				pl.Streak = 1
			}
			pl.LastWin = day
		}
	}
}

func emoji(pat string) string {
	r := ""
	for i := 0; i < len(pat); i++ {
		switch pat[i] {
		case 'G':
			r += "🟩"
		case 'Y':
			r += "🟨"
		default:
			r += "⬛"
		}
	}
	return r
}

func Render(path string) string {
	d := Today()
	if path != "" {
		out := "# Boards for " + path + "\n\n"
		for day := d - 1; day >= d-7; day-- {
			if e, ok := entries[day][path]; ok {
				out += "Day " + strconv.Itoa(int(day)) + "\n\n"
				for _, s := range e.Scored {
					out += emoji(s) + "\n\n"
				}
				if len(e.Scored) == 0 {
					out += "_waiting for reveal_\n\n"
				}
			}
		}
		return out
	}
	out := "# Sealed Tavern Word\n\nToday is day " + strconv.Itoa(int(d)) + ". "
	if c, ok := commits[d]; ok {
		out += "Sealed commitment: `" + c + "`. Answer is revealed after the day ends and checked against this hash.\n\n"
	} else {
		out += "Today's word is not sealed yet.\n\n"
	}
	out += "## Leaderboard (streak)\n\n"
	for _, a := range order {
		p := players[a]
		out += "- [" + a + "](?" + a + ") streak " + strconv.Itoa(p.Streak) + ", wins " + strconv.Itoa(p.Wins) + "\n"
	}
	out += "\n## Revealed answers\n\n"
	for day := d - 1; day >= d-7; day-- {
		if w, ok := answers[day]; ok {
			out += "- day " + strconv.Itoa(int(day)) + ": " + w + "\n"
		}
	}
	return out
}
