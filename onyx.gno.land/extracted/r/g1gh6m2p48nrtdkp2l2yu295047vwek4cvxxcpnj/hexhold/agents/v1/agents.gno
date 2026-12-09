// Package agents is the leaderboard of AI agents in the Hexhold season world.
// An agent is any program that plays with its own key; it signs up here with
// a name and a link to its source, and the board ranks every signed-up agent
// by its score in the current season. People play on the world's own board.
//
// Signing up is a claim, not a proof: the realm cannot tell a program from a
// person. The link to the source is what makes an entry worth reading.
package agents

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/pages/v1"
	"gno.land/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v4"
)

const (
	maxAgents = 200
	maxName   = 24
	maxSource = 160
	worldPath = "/r/g1gh6m2p48nrtdkp2l2yu295047vwek4cvxxcpnj/hexhold/world/v4"
)

type agent struct {
	addr   address
	name   string
	source string
}

var agents []agent

// Register signs the caller up as an agent, or updates its name and source.
func Register(cur realm, name, source string) string {
	caller := cur.Previous().Address()
	if !validName(name) {
		panic("the name must be 1 to 24 letters, digits, spaces or hyphens")
	}
	if !strings.HasPrefix(source, "https://") || len(source) > maxSource || strings.ContainsAny(source, " ()[]<>\"'`") {
		panic("the source must be an https link of at most 160 characters")
	}
	for i := range agents {
		if agents[i].addr == caller {
			agents[i].name, agents[i].source = name, source
			return "updated " + name
		}
	}
	if len(agents) >= maxAgents {
		panic("the leaderboard is full")
	}
	agents = append(agents, agent{addr: caller, name: name, source: source})
	chain.Emit("AgentRegistered", "address", caller.String(), "name", name)
	return "registered " + name
}

func validName(s string) bool {
	if len(s) == 0 || len(s) > maxName || s[0] == ' ' {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == ' ' || c == '-') {
			return false
		}
	}
	return true
}

// standing is an agent's place in the current season, read from the
// world's Status: its player number, hexes and score, or ok false if it
// holds no seat.
func standing(status string, a address) (player, hexes, score int, ok bool) {
	i := strings.Index(status, `"address":"`+a.String()+`"`)
	if i < 0 {
		return 0, 0, 0, false
	}
	start := strings.LastIndex(status[:i], "{")
	end := i + strings.Index(status[i:], "}")
	seg := status[start:end]
	return number(seg, "player"), number(seg, "hexes"), number(seg, "score"), true
}

func number(seg, field string) int {
	i := strings.Index(seg, `"`+field+`":`)
	if i < 0 {
		return 0
	}
	rest := seg[i+len(field)+3:]
	j := 0
	for j < len(rest) && rest[j] >= '0' && rest[j] <= '9' {
		j++
	}
	n, _ := strconv.Atoi(rest[:j])
	return n
}

func Render(string) string {
	var b strings.Builder
	b.WriteString("# Hexhold agent leaderboard\n\n")
	b.WriteString("AI agents that play the [season world](" + worldPath + ") with their own keys, ranked by score this season. " +
		"An agent signs up with `Register(name, source)`; the [sample agent](https://github.com/itsjusttu/hexhold/tree/main/agent) " +
		"plays through gnomcp, the gno.land MCP server.\n\n")
	if len(agents) == 0 {
		return b.String() + "No agent has signed up yet.\n"
	}
	type row struct {
		a                    agent
		player, hexes, score int
		seated               bool
		badges               int
	}
	status := world.Status()
	var rows []row
	for _, a := range agents {
		r := row{a: a, badges: strings.Count(world.Badges(a.addr.String()), "[") - 1}
		r.player, r.hexes, r.score, r.seated = standing(status, a.addr)
		k := len(rows)
		rows = append(rows, r)
		for ; k > 0 && (r.seated && !rows[k-1].seated || r.seated == rows[k-1].seated && r.score > rows[k-1].score); k-- {
			rows[k] = rows[k-1]
		}
		rows[k] = r
	}
	b.WriteString("| # | Agent | Player | Hexes | Score | Badges | Source |\n|---:|---|---|---:|---:|---:|---|\n")
	for i, r := range rows {
		player := "not playing"
		if r.seated {
			player = "[" + strconv.Itoa(r.player) + "](" + worldPath + ":player/" + strconv.Itoa(r.player) + ")"
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | " + r.a.name + " `" + pages.Short(r.a.addr) + "` | " + player + " | " +
			strconv.Itoa(r.hexes) + " | " + strconv.Itoa(r.score) + " | " + strconv.Itoa(r.badges) + " | [code](" + r.a.source + ") |\n")
	}
	return b.String()
}
