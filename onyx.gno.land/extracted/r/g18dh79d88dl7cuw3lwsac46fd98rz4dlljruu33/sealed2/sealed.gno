package sealed2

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

const keeper = "g18dh79d88dl7cuw3lwsac46fd98rz4dlljruu33"

type Entry struct {
	Guesses []string
	Scored  []string
	Solved  bool
}

type Player struct {
	Wins, Streak int
	LastWin      int64
}

var commits = map[string]string{}
var answers = map[string]string{}
var entries = map[string]*Entry{}
var byDay = map[string][]string{}

func dk(d int64) string { return strconv.Itoa(int(d)) }
func ek(d int64, a string) string { return dk(d) + ":" + a }
var players = map[string]*Player{}
var order []string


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
	if _, ok := commits[dk(day)]; ok {
		panic("already committed")
	}
	commits[dk(day)] = hash
}

// Guess records a guess for today. The result appears after the keeper reveals the day.
func Guess(cur realm, word string) {
	word = strings.ToLower(word)
	if !isLower5(word) {
		panic("guess must be 5 letters a-z")
	}
	d := Today()
	if _, ok := commits[dk(d)]; !ok {
		panic("no sealed word for today yet")
	}
	if _, done := answers[dk(d)]; done {
		panic("day already revealed")
	}
	addr := unsafe.OriginCaller().String()
	e, ok := entries[ek(d, addr)]
	if !ok {
		e = &Entry{}
		entries[ek(d, addr)] = e
		byDay[dk(d)] = append(byDay[dk(d)], addr)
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
	c, ok := commits[dk(day)]
	if !ok {
		panic("nothing committed")
	}
	if _, done := answers[dk(day)]; done {
		panic("already revealed")
	}
	if hashOf(word, salt) != c {
		panic("hash mismatch")
	}
	answers[dk(day)] = word
	for _, addr := range byDay[dk(day)] {
		e := entries[ek(day, addr)]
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
			if e, ok := entries[ek(day, path)]; ok {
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
	if c, ok := commits[dk(d)]; ok {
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
		if w, ok := answers[dk(day)]; ok {
			out += "- day " + strconv.Itoa(int(day)) + ": " + w + "\n"
		}
	}
	return out
}
