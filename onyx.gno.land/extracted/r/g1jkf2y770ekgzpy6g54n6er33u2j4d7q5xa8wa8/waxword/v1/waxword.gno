// Package waxword is a five-letter word game on Gno.land with two modes.
//
// Daily: one puzzle a day (00:00 UTC rollover) for everyone, six guesses,
// Wordle-style marks, streaks, a guess distribution and a per-day
// leaderboard. Nobody posts the puzzle: the first guess of a new day "breaks
// the seal" and draws the answer from a rolling sha256 seed that mixes the
// previous seed, the day number, the opening block height, the opener's
// address and a digest of every guess made the day before. Nobody, not even
// the deployer, can know a day's word before that day opens.
//
// Duels: a player seals a word for a friend (or anyone) as
// sha256("waxword:v1:" + word + ":" + salt). The word never touches the
// chain until the end. The challenger guesses, the setter answers each guess
// with marks, and at the end the setter unseals. The realm then replays the
// whole game against the revealed word: one false mark and the setter is
// branded a liar and loses. A setter who goes silent forfeits after 24h.
//
// Scoring, dictionaries, commitments and SVG boards live in the reusable
// package gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/wordplay/v1
// and the word lists in .../fivewords/v1.
package waxword

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/fivewords/v1"
	wp "gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/wordplay/v1"
)

// Tunables.
const (
	SecondsPerDay = 86400
	DuelTimeout   = 24 * 3600 // seconds a silent side gets before the other may claim
	MaxClueLen    = 60
	NoRepeatTries = 8 // re-draws to avoid an answer already used
)

// Day is one daily puzzle.
type Day struct {
	Num      int
	answer   string // in realm state: see README "What is public"
	Opened   int64  // block height of the first guess
	OpenedAt int64  // unix time of the first guess
	Opener   address
	plays    *avl.Tree // address -> *Play
	Order    []address // players in order of their first guess
	Solvers  []address // players in order of solving
	Guesses  int
	digest   [32]byte // running hash of all guesses: entropy for tomorrow
}

// Play is one player's game on one day.
type Play struct {
	Player   address
	Day      int
	Hard     bool
	Guesses  []string
	Marks    []string
	Solved   bool
	Done     bool
	Started  int64 // heights
	Finished int64
}

// Player aggregates one address's history.
type Player struct {
	Addr       address
	Hard       bool // hard-mode preference, applied when a new day starts
	Played     int
	Won        int
	Fails      int
	Streak     int
	BestStreak int
	LastSolved int // day number of the last solve
	Dist       [wp.MaxGuesses]int
	Days       []int // days played, oldest first

	DuelsSet    int
	DuelsPlayed int // as challenger
	DuelWins    int
	DuelLosses  int
	Lies        int // caught marking falsely
	Forfeits    int // went silent as a setter
}

var (
	launchDay  int64 // unix day of puzzle #1
	seed       [32]byte
	lastOpened int             // latest day opened so far
	days       = avl.NewTree() // dayKey -> *Day
	players    = avl.NewTree() // address -> *Player
	used       = avl.NewTree() // answer -> day number
	allGuesses int
	playerURL  string
)

func init() {
	now := time.Now().Unix()
	launchDay = now / SecondsPerDay
	seed = sha256.Sum256([]byte("waxword genesis|" + strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + strconv.FormatInt(now, 10)))
}

// ---------------------------------------------------------------- daily

// Guess plays one word on today's puzzle and returns its marks: five of
// g (right spot), y (elsewhere in the word) or x (not in the word).
func Guess(cur realm, word string) string {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	w := mustWord(word)
	n := Today()
	d := openDay(n, caller)
	pl := getPlayer(caller)

	p := d.play(caller)
	if p == nil {
		p = &Play{Player: caller, Day: n, Hard: pl.Hard, Started: runtime.ChainHeight()}
		d.plays.Set(caller.String(), p)
		d.Order = append(d.Order, caller)
		pl.Played++
		pl.Days = append(pl.Days, n)
	}
	if p.Done {
		panic("you already finished puzzle #" + itoa(n) + "; a new one opens at 00:00 UTC")
	}
	if p.Hard {
		must(wp.CheckHard(w, p.Guesses, p.Marks))
	}

	m := wp.Score(w, d.answer)
	p.Guesses = append(p.Guesses, w)
	p.Marks = append(p.Marks, m)
	d.Guesses++
	allGuesses++
	d.digest = sha256.Sum256([]byte(string(d.digest[:]) + caller.String() + w))

	switch {
	case wp.IsSolved(m):
		p.Solved, p.Done, p.Finished = true, true, runtime.ChainHeight()
		d.Solvers = append(d.Solvers, caller)
		pl.Won++
		pl.Dist[len(p.Guesses)-1]++
		if pl.LastSolved == n-1 && pl.LastSolved > 0 {
			pl.Streak++
		} else {
			pl.Streak = 1
		}
		pl.LastSolved = n
		if pl.Streak > pl.BestStreak {
			pl.BestStreak = pl.Streak
		}
	case len(p.Guesses) == wp.MaxGuesses:
		p.Done, p.Finished = true, runtime.ChainHeight()
		pl.Fails++
		pl.Streak = 0
	}
	chain.Emit("Guess", "day", itoa(n), "by", caller.String(), "round", itoa(len(p.Guesses)), "marks", m)
	return m
}

// SetHardMode turns hard mode on or off for your next puzzle: every green
// must stay in place and every yellow letter must be reused. Hard-mode
// results get a star on the leaderboard.
func SetHardMode(cur realm, on bool) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	getPlayer(caller).Hard = on
	// still allowed to switch today if you have not guessed yet
	if d := getDay(Today()); d != nil {
		if p := d.play(caller); p != nil && len(p.Guesses) == 0 {
			p.Hard = on
		}
	}
}

// SetPlayerURL sets the web player link shown on pages. Namespace owner only.
func SetPlayerURL(cur realm, url string) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	if caller != namespaceOwner(cur.PkgPath()) {
		panic("only the realm namespace owner can set the player URL")
	}
	if url != "" && !strings.HasPrefix(url, "https://") {
		panic("player URL must start with https://")
	}
	if strings.ContainsAny(url, " ()[]<>\"'") {
		panic("player URL contains forbidden characters")
	}
	playerURL = url
}

// Today returns the current puzzle number (1 = the launch day, UTC).
func Today() int {
	n := int(time.Now().Unix()/SecondsPerDay-launchDay) + 1
	if n < 1 {
		n = 1
	}
	return n
}

// Answer reveals a past day's word. Today's word stays sealed.
func Answer(day int) string {
	if day >= Today() {
		panic("puzzle #" + itoa(day) + " is still sealed")
	}
	d := getDay(day)
	if d == nil {
		panic("nobody broke the seal on puzzle #" + itoa(day))
	}
	return d.answer
}

// openDay returns day n, drawing its answer on first use.
func openDay(n int, opener address) *Day {
	if d := getDay(n); d != nil {
		return d
	}
	var prev [32]byte
	if pd := getDay(lastOpened); pd != nil {
		prev = pd.digest
	}
	h := runtime.ChainHeight()
	seed = sha256.Sum256([]byte(string(seed[:]) + "|" + itoa(n) + "|" + strconv.FormatInt(h, 10) + "|" + opener.String() + "|" + string(prev[:])))
	answer := drawAnswer(seed)
	d := &Day{
		Num:      n,
		answer:   answer,
		Opened:   h,
		OpenedAt: time.Now().Unix(),
		Opener:   opener,
		plays:    avl.NewTree(),
	}
	days.Set(dayKey(n), d)
	used.Set(answer, n)
	if n > lastOpened {
		lastOpened = n
	}
	chain.Emit("BreakSeal", "day", itoa(n), "by", opener.String())
	return d
}

// drawAnswer maps a seed onto the answer pool, re-drawing a few times to
// avoid repeating an earlier answer.
func drawAnswer(s [32]byte) string {
	w := ""
	for k := 0; k < NoRepeatTries; k++ {
		v := uint64(0)
		for i := 0; i < 8; i++ {
			v = v<<8 | uint64(s[i])
		}
		w = fivewords.Answers.At(int(v % uint64(fivewords.Answers.Len())))
		if !used.Has(w) {
			return w
		}
		s = sha256.Sum256(s[:])
	}
	return w
}

func (d *Day) play(a address) *Play {
	if v := d.plays.Get(a.String()); v != nil {
		return v.(*Play)
	}
	return nil
}

func getDay(n int) *Day {
	if n < 1 {
		return nil
	}
	if v := days.Get(dayKey(n)); v != nil {
		return v.(*Day)
	}
	return nil
}

func getPlayer(a address) *Player {
	if v := players.Get(a.String()); v != nil {
		return v.(*Player)
	}
	p := &Player{Addr: a}
	players.Set(a.String(), p)
	return p
}

// CurrentStreak is the streak still alive today (solved yesterday or today).
func (p *Player) CurrentStreak(today int) int {
	if p.LastSolved >= today-1 && p.LastSolved > 0 {
		return p.Streak
	}
	return 0
}

// ---------------------------------------------------------------- helpers

func assertCurrent(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
}

func mustWord(word string) string {
	w, err := wp.Normalize(word)
	must(err)
	if !fivewords.Guesses.Has(w) {
		panic("\"" + w + "\" is not in the word list")
	}
	return w
}

// mustText validates short free text (clues): a safe character set that
// cannot break Markdown, SVG or JSON.
func mustText(t string, max int) string {
	t = strings.TrimSpace(t)
	if len(t) > max {
		panic("text must be at most " + itoa(max) + " characters")
	}
	for i := 0; i < len(t); i++ {
		c := t[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			strings.IndexByte(" -'.,!?&:", c) >= 0
		if !ok {
			panic("clue may only use letters, digits, spaces and - ' . , ! ? & :")
		}
	}
	return t
}

func namespaceOwner(pkgPath string) address {
	parts := strings.Split(pkgPath, "/")
	if len(parts) < 3 {
		return ""
	}
	a := address(parts[2])
	if !a.IsValid() {
		return ""
	}
	return a
}

func dayKey(n int) string {
	s := itoa(n)
	return strings.Repeat("0", 8-len(s)) + s
}

func itoa(n int) string { return strconv.Itoa(n) }

func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func fivewordsAnswersLen() int { return fivewords.Answers.Len() }
