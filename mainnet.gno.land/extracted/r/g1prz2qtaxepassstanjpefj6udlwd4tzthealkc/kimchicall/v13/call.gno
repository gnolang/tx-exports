// Package kimchicall is a small game built on Kimchi Board: call whether a
// coin's kimchi premium will be higher or lower three rounds from now. It
// pays points only, no coins.
//
// It is also the reference consumer of the board. It reads confirmed rounds
// through the board's read functions, takes its base from the round that
// just ended and settles a call only after its target round has ended, so
// no later report can change either value.
package kimchicall

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	board "gno.land/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v13"
)

const (
	// Horizon is how many rounds after the current one a call is judged.
	Horizon int64 = 3
	// MaxOpen is how many unsettled calls one address may hold.
	MaxOpen = 3
	// topN is the length of the scoreboard.
	topN = 10
	// listN bounds each list on the page so rendering cost stays flat.
	listN = 20
	// sweepN is how many ended calls, anyone's, oldest first, every Open
	// and Settle also settles, so a losing call cannot stay unsettled.
	sweepN = 5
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

// Player is a scoreboard row. Points are wins minus losses, so calling
// often does not pay by itself.
type Player struct {
	Addr    address
	Points  int
	Wins    int
	Losses  int
	Calls   int
	OpenIDs []int // oldest first
	Recent  []int // the newest listN calls, for the player page
	Streak  int
	Best    int
}

var (
	calls   avl.Tree // padded id -> *Call
	players avl.Tree // address -> *Player
	top     []address
	queue   []int // open call ids, oldest first
	nextID  = 1
	settled int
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

func getCall(id int) *Call {
	v := calls.Get(callKey(id))
	if v == nil {
		return nil
	}
	return v.(*Call)
}

// Open places a call that asset's premium on venue ("upbit" or "bithumb")
// will be higher (up) or lower in round current+Horizon than in the round
// that just ended, which must be confirmed and can no longer change. Before
// it opens, the caller's ended calls and up to sweepN of anyone's ended
// calls are settled. It returns the call id.
func Open(cur realm, asset, venue string, up bool) int {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if !unsafe.OriginSend().IsZero() {
		panic("Kimchi Call takes no coins; send none")
	}
	if venue != board.VenueUpbit && venue != board.VenueBithumb {
		panic("venue must be upbit or bithumb")
	}
	if !strings.Contains(","+board.Assets()+",", ","+asset+",") {
		panic("unknown coin " + asset + "; tracked: " + board.Assets())
	}
	who := cur.Previous().Address()
	now := time.Now().Unix()
	round := now/board.RoundSeconds - 1
	ppm, ok := board.PremiumAt(asset, venue, round)
	if !ok {
		panic("the round that just ended (" + strconv.FormatInt(round, 10) + ") has no confirmed premium for " + asset + " on " + venue + "; try in the next round")
	}
	sweep(now)
	p := playerOf(who)
	settleMatured(p, now)
	if len(p.OpenIDs) >= MaxOpen {
		panic("at most " + strconv.Itoa(MaxOpen) + " open calls; wait for one to end")
	}
	// one open call per coin (on either exchange, whose premiums move
	// together), so higher and lower cannot be called together for a sure point
	for _, id := range p.OpenIDs {
		if c := getCall(id); c != nil && c.Asset == asset {
			panic("you already have an open call on " + asset + " (call " + strconv.Itoa(id) + ")")
		}
	}
	c := &Call{
		ID: nextID, Player: who, Asset: asset, Venue: venue, Up: up,
		BaseRound: round, BasePPM: ppm, TargetRound: now/board.RoundSeconds + Horizon,
		Opened: now, State: "open",
	}
	calls.Set(callKey(c.ID), c)
	nextID++
	queue = append(queue, c.ID)
	p.OpenIDs = append(p.OpenIDs, c.ID)
	p.Recent = append(p.Recent, c.ID)
	if len(p.Recent) > listN {
		p.Recent = p.Recent[len(p.Recent)-listN:]
	}
	p.Calls++
	return c.ID
}

// Settle closes a call once its target round has ended, together with the
// same player's other ended calls, oldest first, so streaks follow the
// order the calls were made. Anyone can settle any call. A target round that
// ended without reaching the board's quorum, or that has left the board's
// history, voids the call.
func Settle(cur realm, id int) string {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	c := getCall(id)
	if c == nil {
		panic("unknown call")
	}
	if c.State != "open" {
		panic("call already " + c.State)
	}
	now := time.Now().Unix()
	if now < board.RoundTime(c.TargetRound+1) {
		panic("target round " + strconv.FormatInt(c.TargetRound, 10) + " has not ended yet")
	}
	settleMatured(playerOf(c.Player), now)
	sweep(now)
	return c.State
}

// sweep settles up to sweepN ended calls from the front of the queue.
func sweep(now int64) {
	for n := 0; n < sweepN && len(queue) > 0; {
		c := getCall(queue[0])
		if c == nil || c.State != "open" {
			queue = queue[1:]
			continue
		}
		if now < board.RoundTime(c.TargetRound+1) {
			return // targets only grow along the queue
		}
		resolve(c, playerOf(c.Player))
		n++
	}
}

func settleMatured(p *Player, now int64) {
	ids := append([]int{}, p.OpenIDs...)
	for _, id := range ids {
		c := getCall(id)
		if c != nil && c.State == "open" && now >= board.RoundTime(c.TargetRound+1) {
			resolve(c, p)
		}
	}
}

// resolve judges an open call whose target round has ended.
func resolve(c *Call, p *Player) {
	result, ok := board.PremiumAt(c.Asset, c.Venue, c.TargetRound)
	switch {
	case !ok:
		c.State = "void"
	case result == c.BasePPM:
		c.State = "flat"
	case (result > c.BasePPM) == c.Up:
		c.State = "won"
		p.Points++
		p.Wins++
		p.Streak++
		if p.Streak > p.Best {
			p.Best = p.Streak
		}
	default:
		c.State = "lost"
		p.Points--
		p.Losses++
		p.Streak = 0
	}
	c.ResultPPM = result
	settled++
	var keep []int
	for _, id := range p.OpenIDs {
		if id != c.ID {
			keep = append(keep, id)
		}
	}
	p.OpenIDs = keep
	// the call stays in queue; sweep drops settled calls when they reach
	// the front, so settling never walks the whole queue
	if c.State == "won" || c.State == "lost" {
		bumpTop(p)
	}
}

// bumpTop keeps the scoreboard: the topN players by points, ties by who
// got there first.
func bumpTop(p *Player) {
	found := false
	for _, a := range top {
		if a == p.Addr {
			found = true
		}
	}
	if !found {
		top = append(top, p.Addr)
	}
	for i := 1; i < len(top); i++ {
		for j := i; j > 0 && Points(top[j]) > Points(top[j-1]); j-- {
			top[j], top[j-1] = top[j-1], top[j]
		}
	}
	if len(top) > topN {
		top = top[:topN]
	}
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
	if c := getCall(id); c != nil {
		return c.State
	}
	return ""
}

const (
	boardLink = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchiboard/v13"
	callLink  = "/r/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchicall/v13"
)

func dir(up bool) string {
	if up {
		return "higher"
	}
	return "lower"
}

// Render shows the latest calls, the scoreboard and links that open a call
// in gnoweb's action form. "player/<address>" shows one player's calls.
func Render(path string) string {
	if strings.HasPrefix(path, "player/") {
		return renderPlayer(strings.TrimPrefix(path, "player/"))
	}
	var b strings.Builder
	b.WriteString("# Kimchi Call\n\n")
	now := time.Now().Unix()
	thisRound := now / board.RoundSeconds
	b.WriteString(ufmt.Sprintf("Will the kimchi premium on [Kimchi Board](%s) be higher or lower about half an hour from now? A call starts from the round that just ended and is judged on a round about half an hour later, read only once it has ended, so no late report can change either number. Points only, no coins.\n\n",
		boardLink))
	ppm, isOpen := board.PremiumAt("BTC", "upbit", thisRound-1)
	if isOpen {
		end := time.Unix(board.RoundTime(thisRound+Horizon+1), 0).UTC().Add(9 * time.Hour).Format("15:04")
		b.WriteString(ufmt.Sprintf("BTC on Upbit in the round that just ended (%d): **%s**. A call opened now is judged on round %d, which ends at %s KST.\n\n", thisRound-1, kimchi.FormatPPM(ppm), thisRound+Horizon, end))
	} else {
		b.WriteString("> [!WARNING]\n> The round that just ended has no confirmed premium, so calls are closed until the board confirms a round again.\n\n")
	}
	b.WriteString("## Make a call\n\nOne open call per coin. A win is +1 point, a loss -1. Each link opens the call in gnoweb's action form, to sign with your wallet.\n\n")
	if isOpen {
		b.WriteString("| Coin | Upbit | Bithumb |\n|---|---|---|\n")
		for _, sym := range []string{"BTC", "ETH", "XRP", "SOL"} {
			b.WriteString("| " + sym + " |")
			for _, venue := range []string{"upbit", "bithumb"} {
				b.WriteString(ufmt.Sprintf(" [higher](%s$help&func=Open&asset=%s&venue=%s&up=true) / [lower](%s$help&func=Open&asset=%s&venue=%s&up=false) |",
					callLink, sym, venue, callLink, sym, venue))
			}
			b.WriteString("\n")
		}
		b.WriteString("\n")
	} else {
		b.WriteString("The links come back when the board confirms a round.\n\n")
	}
	b.WriteString("Anyone can settle an ended call; your own ended calls also settle when you open the next one.\n\n")

	var open, done []*Call
	scanned := 0
	calls.ReverseIterate("", "", func(_ string, v any) bool {
		c := v.(*Call)
		if c.State == "open" {
			if len(open) < listN {
				open = append(open, c)
			}
		} else if len(done) < listN {
			done = append(done, c)
		}
		scanned++
		return scanned >= 5*listN || (len(open) >= listN && len(done) >= listN)
	})
	b.WriteString("## Latest open calls\n\n")
	if len(open) == 0 {
		b.WriteString("None.\n\n")
	} else {
		now := time.Now().Unix()
		b.WriteString("| Id | Player | Call | From (round) | Judged on round | Next |\n|--:|---|---|---|--:|---|\n")
		for _, c := range open {
			action := "waiting"
			if now >= board.RoundTime(c.TargetRound+1) {
				action = ufmt.Sprintf("[settle](%s$help&func=Settle&id=%d)", callLink, c.ID)
			}
			b.WriteString(ufmt.Sprintf("| %d | %s | %s %s on %s | %s (%d) | %d | %s |\n",
				c.ID, short(c.Player), c.Asset, dir(c.Up), venueName(c.Venue), kimchi.FormatPPM(c.BasePPM), c.BaseRound, c.TargetRound, action))
		}
		b.WriteString("\n")
	}
	b.WriteString(ufmt.Sprintf("## Scoreboard\n\n%d calls, %d settled. Points are wins minus losses.\n\n", nextID-1, settled))
	if len(top) == 0 {
		b.WriteString("No points yet.\n\n")
	} else {
		b.WriteString("| Player | Points | Won | Lost | Best streak |\n|---|--:|--:|--:|--:|\n")
		for _, a := range top {
			v := players.Get(a.String())
			if v == nil {
				continue
			}
			p := v.(*Player)
			b.WriteString(ufmt.Sprintf("| [%s](%s:player/%s) | %d | %d | %d | %d |\n", short(p.Addr), callLink, p.Addr.String(), p.Points, p.Wins, p.Losses, p.Best))
		}
		b.WriteString("\n")
	}
	b.WriteString("## Latest results\n\n")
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
				c.ID, short(c.Player), c.Asset, dir(c.Up), venueName(c.Venue),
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

func renderPlayer(addr string) string {
	v := players.Get(addr)
	if v == nil {
		return "# Player not found\n\n[Back to Kimchi Call](" + callLink + ")\n"
	}
	p := v.(*Player)
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\nPoints %d (won %d, lost %d), best streak %d, %d calls.\n\n", short(p.Addr), p.Points, p.Wins, p.Losses, p.Best, p.Calls))
	b.WriteString("| Id | Call | From (round) | Judged on round | Result |\n|--:|---|---|--:|---|\n")
	for k := len(p.Recent) - 1; k >= 0; k-- {
		c := getCall(p.Recent[k])
		if c == nil {
			continue
		}
		res := c.State
		switch {
		case c.State == "open" && now >= board.RoundTime(c.TargetRound+1):
			res = ufmt.Sprintf("ended, [settle](%s$help&func=Settle&id=%d)", callLink, c.ID)
		case c.State == "won" || c.State == "lost" || c.State == "flat":
			res = c.State + " at " + kimchi.FormatPPM(c.ResultPPM)
		}
		b.WriteString(ufmt.Sprintf("| %d | %s %s on %s | %s (%d) | %d | %s |\n",
			c.ID, c.Asset, dir(c.Up), venueName(c.Venue), kimchi.FormatPPM(c.BasePPM), c.BaseRound, c.TargetRound, res))
	}
	b.WriteString("\n[Back to Kimchi Call](" + callLink + ")\n")
	return b.String()
}

// venueName is how the pages write an exchange.
func venueName(v string) string {
	switch v {
	case "upbit":
		return "Upbit"
	case "bithumb":
		return "Bithumb"
	}
	return v
}
