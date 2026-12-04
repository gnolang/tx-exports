package liarsdice

import (
	"strconv"
	"strings"
)

// Read-only JSON API for the web app (query with vm/qeval).
// Every string written here is either realm-generated or validated at input
// (names are restricted to a safe character set), so no escaping is needed
// beyond quoting.

// GameJSON returns the public state of one game.
// Dice faces only appear in history, after they were revealed.
func GameJSON(id int) string {
	g := getGame(id)
	if g == nil {
		return "null"
	}
	return gameJSON(g, true)
}

// ListJSON returns the most recent games (newest first), without history.
func ListJSON(limit int) string {
	if limit <= 0 || limit > 50 {
		limit = 50
	}
	var parts []string
	games.ReverseIterate("", "", func(_ string, v any) bool {
		parts = append(parts, gameJSON(v.(*Game), false))
		return len(parts) >= limit
	})
	return "[" + strings.Join(parts, ",") + "]"
}

// PlayerJSON returns a player's stats and the ids of the games they sit at
// that are not over yet.
func PlayerJSON(addr string) string {
	var b strings.Builder
	b.WriteString("{")
	var st *Stats
	if v := stats.Get(addr); v != nil {
		st = v.(*Stats)
	}
	if st == nil {
		st = &Stats{}
	}
	b.WriteString(`"played":` + strconv.Itoa(st.Played) + `,"wins":` + strconv.Itoa(st.Wins) +
		`,"caughtLiars":` + strconv.Itoa(st.CaughtLiars) + `,"caught":` + strconv.Itoa(st.Caught) +
		`,"earned":` + strconv.FormatInt(st.Earned, 10) + `,"active":[`)
	first := true
	scanned := 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		scanned++
		if scanned > maxScan {
			return true
		}
		g := v.(*Game)
		if g.Phase == PhaseFinished || g.Phase == PhaseCancelled {
			return false
		}
		for _, p := range g.Players {
			if p.Addr.String() == addr {
				if !first {
					b.WriteString(",")
				}
				first = false
				b.WriteString(strconv.Itoa(g.ID))
				break
			}
		}
		return false
	})
	b.WriteString("]}")
	return b.String()
}

// LeaderboardJSON returns the top players.
func LeaderboardJSON() string {
	var parts []string
	for _, s := range topPlayers(20) {
		parts = append(parts, `{"addr":"`+s.Addr.String()+`","played":`+strconv.Itoa(s.Played)+
			`,"wins":`+strconv.Itoa(s.Wins)+`,"caughtLiars":`+strconv.Itoa(s.CaughtLiars)+
			`,"caught":`+strconv.Itoa(s.Caught)+`,"earned":`+strconv.FormatInt(s.Earned, 10)+`}`)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

// Now returns the chain time (unix seconds) as seen by the latest block.
func Now() int64 { return now() }

func gameJSON(g *Game, withHistory bool) string {
	var b strings.Builder
	b.WriteString(`{"id":` + strconv.Itoa(g.ID))
	b.WriteString(`,"name":"` + g.Name + `"`)
	b.WriteString(`,"creator":"` + g.Creator.String() + `"`)
	b.WriteString(`,"maxPlayers":` + strconv.Itoa(g.MaxPlayers))
	b.WriteString(`,"startDice":` + strconv.Itoa(g.StartDice))
	b.WriteString(`,"timeoutSec":` + strconv.FormatInt(g.TimeoutSec, 10))
	b.WriteString(`,"stake":` + strconv.FormatInt(g.Stake, 10))
	b.WriteString(`,"pot":` + strconv.FormatInt(g.Pot, 10))
	b.WriteString(`,"phase":"` + g.Phase.String() + `"`)
	b.WriteString(`,"round":` + strconv.Itoa(g.Round))
	b.WriteString(`,"seed":"` + g.Seed + `"`)
	b.WriteString(`,"turn":` + strconv.Itoa(g.Turn))
	b.WriteString(`,"challenger":` + strconv.Itoa(g.Challenger))
	b.WriteString(`,"deadline":` + strconv.FormatInt(g.Deadline, 10))
	b.WriteString(`,"winner":` + strconv.Itoa(g.Winner))
	b.WriteString(`,"diceInPlay":` + strconv.Itoa(g.diceInPlay()))
	b.WriteString(`,"now":` + strconv.FormatInt(now(), 10))

	b.WriteString(`,"players":[`)
	for i, p := range g.Players {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(`{"addr":"` + p.Addr.String() + `","dice":` + strconv.Itoa(p.Dice) +
			`,"committed":` + boolStr(p.Commit != "") + `,"commit":"` + p.Commit + `"` +
			`,"revealed":` + boolStr(p.Revealed) + `,"eliminated":` + boolStr(p.Eliminated) +
			`,"forfeited":` + boolStr(p.Forfeited) + `}`)
	}
	b.WriteString(`]`)

	b.WriteString(`,"bids":[`)
	for i, bd := range g.Bids {
		if i > 0 {
			b.WriteString(",")
		}
		b.WriteString(bidJSON(bd))
	}
	b.WriteString(`]`)

	if withHistory {
		b.WriteString(`,"history":[`)
		for i, o := range g.History {
			if i > 0 {
				b.WriteString(",")
			}
			b.WriteString(`{"round":` + strconv.Itoa(o.Round) + `,"kind":"` + o.Kind + `"` +
				`,"bid":` + bidJSON(o.Bid) + `,"challenger":` + strconv.Itoa(o.Challenger) +
				`,"count":` + strconv.Itoa(o.Count) + `,"loser":` + strconv.Itoa(o.Loser) +
				`,"seats":` + intsJSON(o.Seats) + `,"out":` + intsJSON(o.Out) + `,"faces":[`)
			for k, f := range o.Faces {
				if k > 0 {
					b.WriteString(",")
				}
				b.WriteString(intsJSON(f))
			}
			b.WriteString(`]}`)
		}
		b.WriteString(`]`)
		b.WriteString(`,"ranking":` + intsJSON(g.Ranking))
	}
	b.WriteString(`}`)
	return b.String()
}

func bidJSON(bd Claim) string {
	return `{"seat":` + strconv.Itoa(bd.Seat) + `,"qty":` + strconv.Itoa(bd.Qty) + `,"face":` + strconv.Itoa(bd.Face) + `}`
}

func intsJSON(xs []int) string {
	parts := make([]string, len(xs))
	for i, x := range xs {
		parts[i] = strconv.Itoa(x)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

func boolStr(v bool) string {
	if v {
		return "true"
	}
	return "false"
}
