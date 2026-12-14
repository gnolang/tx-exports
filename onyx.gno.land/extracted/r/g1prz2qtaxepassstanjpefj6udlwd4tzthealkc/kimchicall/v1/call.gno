// Package kimchicall is a small game built on Kimchi Board: call whether a
// coin's kimchi premium will be higher or lower three rounds from now. It
// pays points only, no coins.
//
// It is also the reference consumer of the board. It reads confirmed rounds
// through the board's read functions, refuses to open a call on a stale
// board (kimchi.Fresh), and settles each call on the board's confirmed
// round, never on a single report.
package kimchicall

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v1"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	board "gno.land/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v1"
)

const (
	// Horizon is how many rounds ahead a call is settled.
	Horizon int64 = 3
	// MaxOpen is how many unsettled calls one address may hold.
	MaxOpen = 3
	// VoidAfter is how many rounds past the target a call waits for a
	// confirmed round before it is voided.
	VoidAfter int64 = 6
)

// Call is one prediction.
type Call struct {
	ID          int
	Player      address
	Asset       string
	Venue       string
	Up          bool
	BaseRound   int64
	BasePPM     int64
	TargetRound int64
	Opened      int64
	State       string // "open", "won", "lost", "flat", "void"
	ResultPPM   int64
}

// Player is a scoreboard row.
type Player struct {
	Addr   address
	Points int
	Calls  int
	Open   int
	Streak int
	Best   int
}

var (
	calls   avl.Tree // padded id -> *Call
	players avl.Tree // address -> *Player
	nextID  = 1
)

func callKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 9 {
		s = "0" + s
	}
	return s
}

func playerOf(a address) *Player {
	if v := players.Get(a.String()); v != nil {
		return v.(*Player)
	}
	p := &Player{Addr: a}
	players.Set(a.String(), p)
	return p
}

// Open places a call that asset's premium on venue ("upbit" or "bithumb")
// will be higher (up) or lower than in the newest confirmed round, judged
// Horizon rounds later. It returns the call id.
func Open(cur realm, asset, venue string, up bool) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	who := cur.Previous().Address()
	ppm, round, updated, ok := board.Premium(asset, venue)
	if !ok {
		panic("no confirmed premium for " + asset + " on " + venue)
	}
	now := time.Now().Unix()
	if !kimchi.Fresh(updated, now, 2*board.RoundSeconds) {
		panic("the board has no fresh confirmed round, try later")
	}
	p := playerOf(who)
	if p.Open >= MaxOpen {
		panic("settle an open call first, at most " + strconv.Itoa(MaxOpen) + " open")
	}
	c := &Call{
		ID: nextID, Player: who, Asset: asset, Venue: venue, Up: up,
		BaseRound: round, BasePPM: ppm, TargetRound: round + Horizon,
		Opened: now, State: "open",
	}
	calls.Set(callKey(c.ID), c)
	nextID++
	p.Open++
	p.Calls++
	return c.ID
}

// Settle closes a call once the board has confirmed its target round.
// Anyone can settle any call. A call whose target round was never
// confirmed is voided VoidAfter rounds later.
func Settle(cur realm, id int) string {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := calls.Get(callKey(id))
	if v == nil {
		panic("unknown call")
	}
	c := v.(*Call)
	if c.State != "open" {
		panic("call already " + c.State)
	}
	p := playerOf(c.Player)
	result, ok := board.PremiumAt(c.Asset, c.Venue, c.TargetRound)
	if !ok {
		if time.Now().Unix() < board.RoundTime(c.TargetRound+VoidAfter) {
			panic("target round " + strconv.FormatInt(c.TargetRound, 10) + " is not confirmed yet")
		}
		c.State = "void"
		p.Open--
		return c.State
	}
	c.ResultPPM = result
	switch {
	case result == c.BasePPM:
		c.State = "flat"
	case (result > c.BasePPM) == c.Up:
		c.State = "won"
		p.Points++
		p.Streak++
		if p.Streak > p.Best {
			p.Best = p.Streak
		}
	default:
		c.State = "lost"
		p.Streak = 0
	}
	p.Open--
	return c.State
}

// Points returns an address's score.
func Points(a address) int {
	if v := players.Get(a.String()); v != nil {
		return v.(*Player).Points
	}
	return 0
}

// State returns a call's state ("open", "won", "lost", "flat", "void"),
// or "" for an unknown id.
func State(id int) string {
	if v := calls.Get(callKey(id)); v != nil {
		return v.(*Call).State
	}
	return ""
}

const boardLink = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v1"

func dir(up bool) string {
	if up {
		return "higher"
	}
	return "lower"
}

// Render shows the open calls, the scoreboard and the latest results.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Kimchi Call\n\n")
	b.WriteString(ufmt.Sprintf("Will the kimchi premium be higher or lower %d rounds (%d minutes) from now? Calls settle on rounds confirmed by [Kimchi Board](%s). Points only, no coins.\n\n",
		Horizon, Horizon*board.RoundSeconds/60, boardLink))
	if ppm, round, _, ok := board.Premium("BTC", "upbit"); ok {
		b.WriteString(ufmt.Sprintf("BTC on Upbit right now: **%s** (round %d).\n\n", kimchi.FormatPPM(ppm), round))
	}
	b.WriteString("Open a call: `Open(asset, venue, up)`, for example `Open(\"BTC\", \"upbit\", true)`. Settle it after the target round: `Settle(id)`.\n\n")

	var open, done []*Call
	calls.ReverseIterate("", "", func(_ string, v any) bool {
		c := v.(*Call)
		if c.State == "open" {
			open = append(open, c)
		} else if len(done) < 20 {
			done = append(done, c)
		}
		return len(open) >= 50 && len(done) >= 20
	})
	b.WriteString("## Open calls\n\n")
	if len(open) == 0 {
		b.WriteString("None.\n\n")
	} else {
		b.WriteString("| Id | Player | Call | From (round) | Settles at round |\n|--:|---|---|---|--:|\n")
		for _, c := range open {
			b.WriteString(ufmt.Sprintf("| %d | %s | %s %s on %s | %s (%d) | %d |\n",
				c.ID, short(c.Player), c.Asset, dir(c.Up), c.Venue, kimchi.FormatPPM(c.BasePPM), c.BaseRound, c.TargetRound))
		}
		b.WriteString("\n")
	}
	b.WriteString("## Scoreboard\n\n| Player | Points | Calls | Best streak |\n|---|--:|--:|--:|\n")
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Player)
		b.WriteString(ufmt.Sprintf("| %s | %d | %d | %d |\n", short(p.Addr), p.Points, p.Calls, p.Best))
		return false
	})
	b.WriteString("\n## Latest results\n\n")
	if len(done) == 0 {
		b.WriteString("None yet.\n")
	} else {
		b.WriteString("| Id | Player | Call | From | To | Result |\n|--:|---|---|--:|--:|---|\n")
		for _, c := range done {
			to := kimchi.FormatPPM(c.ResultPPM)
			if c.State == "void" {
				to = "none"
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s %s on %s | %s | %s | %s |\n",
				c.ID, short(c.Player), c.Asset, dir(c.Up), c.Venue,
				kimchi.FormatPPM(c.BasePPM), to, c.State))
		}
	}
	return b.String()
}

func short(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:8] + ".." + s[len(s)-4:]
	}
	return s
}
