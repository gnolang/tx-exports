package wordle

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

const MaxAttempts = 6

var words = []string{"crane", "ghost", "pixel", "tavern", "gnome"}

type Player struct {
	Addr     string
	Day      int64
	Guesses  []string
	Patterns []string
	Solved   bool
	Streak   int
	LastWin  int64
	Wins     int
}

var players = map[string]*Player{}
var order []string

// day returns the current day index from block time.
func day() int64 { return time.Now().Unix() / 86400 }

func answerFor(d int64) string {
	list := []string{}
	for _, w := range words {
		if len(w) == 5 {
			list = append(list, w)
		}
	}
	return list[int(d)%len(list)]
}

// Guess submits a 5-letter guess for today's puzzle. Returns the pattern.
func Guess(cur realm, word string) string {
	word = strings.ToLower(word)
	if len(word) != 5 {
		panic("guess must be 5 letters")
	}
	for i := 0; i < 5; i++ {
		if word[i] < 'a' || word[i] > 'z' {
			panic("letters a-z only")
		}
	}
	addr := unsafe.OriginCaller().String()
	d := day()
	p, ok := players[addr]
	if !ok {
		p = &Player{Addr: addr}
		players[addr] = p
		order = append(order, addr)
	}
	if p.Day != d {
		p.Day, p.Guesses, p.Patterns, p.Solved = d, nil, nil, false
	}
	if p.Solved {
		panic("already solved today")
	}
	if len(p.Guesses) >= MaxAttempts {
		panic("no attempts left today")
	}
	pat := Score(word, answerFor(d))
	p.Guesses = append(p.Guesses, word)
	p.Patterns = append(p.Patterns, pat)
	if pat == "GGGGG" {
		p.Solved = true
		p.Wins++
		if p.LastWin == d-1 {
			p.Streak++
		} else {
			p.Streak = 1
		}
		p.LastWin = d
	}
	return pat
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

// Render serves gnoweb. path "" = today's rules + leaderboard; path = address = that player's board.
func Render(path string) string {
	if path != "" {
		p, ok := players[path]
		if !ok {
			return "No games yet for " + path
		}
		out := "# Board for " + p.Addr + "\n\nStreak: " + strconv.Itoa(p.Streak) + " | Wins: " + strconv.Itoa(p.Wins) + "\n\n"
		for _, pt := range p.Patterns {
			out += emoji(pt) + "\n\n"
		}
		return out
	}
	out := "# Gno Daily Tavern Word\n\nGuess today's 5-letter word in " + strconv.Itoa(MaxAttempts) + " tries. Call `Guess`.\n\n## Leaderboard (streak)\n\n"
	for _, a := range order {
		p := players[a]
		out += "- [" + a + "](" + "?" + a + ") streak " + strconv.Itoa(p.Streak) + ", wins " + strconv.Itoa(p.Wins) + "\n"
	}
	return out
}
