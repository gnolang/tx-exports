package tavernbrawl

import (
	"strconv"
	"strings"
)

/* ---------------- gnoweb page ---------------- */

// Render draws the tavern on gnoweb. Paths: "", "fight/<id>", "player/<address>".
func Render(path string) string {
	switch {
	case strings.HasPrefix(path, "fight/"):
		id, err := strconv.Atoi(strings.TrimPrefix(path, "fight/"))
		if err != nil {
			return "# Fight not found"
		}
		return renderFight(id)
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(address(strings.TrimPrefix(path, "player/")))
	}
	return renderHome()
}

func renderHome() string {
	out := []string{
		"# 🍺 Tavern Brawl",
		"A fighting game of mind games. Each round both gnomes pick a secret move at the same time. Moves are sealed as hashes first, then opened, so nobody can switch after seeing yours.",
		"",
		"**Moves:** Punch beats Grab · Kick beats Punch · Grab beats Block and Kick · Block stops Punch and Kick (+30 power) · Special needs full power and beats everything.",
		"",
		"## Boss taverns",
		"| Stage | Boss | Boss HP | Rule | XP |",
		"|---|---|---|---|---|",
	}
	for _, s := range stages {
		rule := "Basic rules"
		if s.Rules.PowerMult > 1 {
			rule = "Power fills twice as fast"
		}
		if s.Rules.Ice {
			rule = "Icy floor: blocked attacks slip"
		}
		out = append(out, "| "+s.Name+" | "+s.Boss+" | "+i64(s.BossHP)+" | "+rule+" | "+i64(s.XP)+" |")
	}

	out = append(out, "", "## Open duels")
	open := 0
	live := []string{}
	fights.ReverseIterate("", "", func(_ string, v any) bool {
		f := v.(*Fight)
		if f.Phase == PhaseOpen && open < 10 {
			out = append(out, "- [Duel #"+strconv.Itoa(f.ID)+"](/r/g163c3f80xdvfdxu6vzzx94hxrs42jesd4md8wnd/tavernbrawl/v2:fight/"+strconv.Itoa(f.ID)+") by "+nameOf(f.Players[0])+", stake "+gnot(f.Stake))
			open++
		}
		if f.Phase != PhaseOpen && f.Phase != PhaseDone && f.Phase != PhaseCancelled && len(live) < 10 {
			live = append(live, "- [Fight #"+strconv.Itoa(f.ID)+"](/r/g163c3f80xdvfdxu6vzzx94hxrs42jesd4md8wnd/tavernbrawl/v2:fight/"+strconv.Itoa(f.ID)+"): "+nameOf(f.Players[0])+" vs "+nameOf(f.Players[1])+", round "+strconv.Itoa(f.Round))
		}
		return open >= 10 && len(live) >= 10
	})
	if open == 0 {
		out = append(out, "No open duels. Start one with `CreateDuel`.")
	}
	out = append(out, "", "## Fights in progress")
	if len(live) == 0 {
		out = append(out, "Nobody is fighting right now.")
	}
	out = append(out, live...)

	out = append(out, "", "## Leaderboard", "| # | Fighter | XP | Boss wins | Duel wins | Net GNOT |", "|---|---|---|---|---|---|")
	for i, p := range topProfiles(10) {
		out = append(out, "| "+strconv.Itoa(i+1)+" | "+nameOf(p.Addr)+" | "+i64(p.XP)+" | "+strconv.Itoa(p.BossWins)+" | "+strconv.Itoa(p.DuelWins)+" | "+gnot(p.Earned)+" |")
	}

	out = append(out, "", "## House honesty", "The house seals every boss move before you play, so it can't switch. It could still stall: boss fights it left unfinished so far: **"+strconv.Itoa(houseTimeouts)+"**.")

	out = append(out, "", "## Recent results")
	if len(recent) == 0 {
		out = append(out, "No fights finished yet.")
	}
	for i := len(recent) - 1; i >= 0; i-- {
		f := mustFight(recent[i])
		out = append(out, "- #"+strconv.Itoa(f.ID)+" "+nameOf(f.Players[0])+" vs "+nameOf(f.Players[1])+": "+resultText(f))
	}
	return strings.Join(out, "\n")
}

func renderFight(id int) string {
	v := fights.Get(fkey(id))
	ok := v != nil
	if !ok {
		return "# Fight not found"
	}
	f := v.(*Fight)
	title := "Duel"
	if f.Boss {
		title = mustStage(f.Stage).Name
	}
	out := []string{
		"# " + title + " · fight #" + strconv.Itoa(f.ID),
		"",
		"| | " + nameOf(f.Players[0]) + " | " + nameOf(f.Players[1]) + " |",
		"|---|---|---|",
		"| HP | " + bar(f.HP[0], f.MaxHP[0]) + " " + i64(f.HP[0]) + " | " + bar(f.HP[1], f.MaxHP[1]) + " " + i64(f.HP[1]) + " |",
		"| Power | " + i64(f.Pow[0]) + "% | " + i64(f.Pow[1]) + "% |",
		"| Gnome | " + fighterText(f, 0) + " | " + fighterText(f, 1) + " |",
		"",
	}
	if f.Stake > 0 {
		out = append(out, "Stake: "+gnot(f.Stake)+" each · pot "+gnot(f.Stake*2), "")
	}
	if f.Phase == PhaseDone || f.Phase == PhaseCancelled {
		out = append(out, "**Result:** "+resultText(f))
	} else {
		out = append(out, "**Now:** "+phaseText(f)+" · round "+strconv.Itoa(f.Round))
		out = append(out, "", "Clocks: "+nameOf(f.Players[0])+" "+clockText(f, 0)+" · "+nameOf(f.Players[1])+" "+clockText(f, 1))
	}
	if len(f.History) > 0 {
		out = append(out, "", "## Rounds", "| Round | "+nameOf(f.Players[0])+" | "+nameOf(f.Players[1])+" | What happened | HP after |", "|---|---|---|---|---|")
		for _, r := range f.History {
			out = append(out, "| "+strconv.Itoa(r.N)+" | "+r.Moves[0].String()+" | "+r.Moves[1].String()+" | "+r.Out.Text+" | "+i64(r.HP[0])+" / "+i64(r.HP[1])+" |")
		}
	}
	return strings.Join(out, "\n")
}

func renderPlayer(a address) string {
	v := profiles.Get(string(a))
	ok := v != nil
	if !ok {
		return "# No fighter at this address yet"
	}
	p := v.(*Profile)
	hat := "Red hat"
	if p.GoldenHat {
		hat = "Golden hat 👑"
	}
	return strings.Join([]string{
		"# " + nameOf(a),
		"- XP: " + i64(p.XP),
		"- Boss fights: " + strconv.Itoa(p.BossWins) + " won, " + strconv.Itoa(p.BossLosses) + " lost",
		"- Duels: " + strconv.Itoa(p.DuelWins) + " won, " + strconv.Itoa(p.DuelLosses) + " lost, net " + gnot(p.Earned),
		"- Class: " + p.Class.String(),
		"- Charm equipped: " + p.Equipped.String(),
		"- Charms owned: " + charmList(p),
		"- Taverns cleared: " + strings.Join(p.Cleared, ", "),
		"- Hat: " + hat,
	}, "\n")
}

/* ---------------- JSON readers for the web app and the house ---------------- */

// FightJSON returns one fight as JSON.
func FightJSON(id int) string {
	v := fights.Get(fkey(id))
	ok := v != nil
	if !ok {
		return "null"
	}
	return fightJSON(v.(*Fight))
}

// OpenDuelsJSON lists duels waiting for an opponent, newest first.
func OpenDuelsJSON() string {
	items := []string{}
	fights.ReverseIterate("", "", func(_ string, v any) bool {
		f := v.(*Fight)
		if f.Phase == PhaseOpen {
			items = append(items, fightJSON(f))
		}
		return len(items) >= 50
	})
	return "[" + strings.Join(items, ",") + "]"
}

// PlayerFightsJSON lists a player's fights that are still running or open,
// newest first, so the web app can resume them after a reload.
func PlayerFightsJSON(a address) string {
	items := []string{}
	fights.ReverseIterate("", "", func(_ string, v any) bool {
		f := v.(*Fight)
		if (f.Players[0] == a || f.Players[1] == a) && f.Phase != PhaseDone && f.Phase != PhaseCancelled {
			items = append(items, fightJSON(f))
		}
		return len(items) >= 20
	})
	return "[" + strings.Join(items, ",") + "]"
}

// LastFightID is the id of the newest fight, so a client can find the fight
// its StartBoss or CreateDuel call just made.
func LastFightID() int {
	return nextID
}

// PendingHouseJSON lists boss fights waiting for the house to act.
// The house's bot polls this.
func PendingHouseJSON() string {
	items := []string{}
	fights.Iterate("", "", func(_ string, v any) bool {
		f := v.(*Fight)
		if f.Boss && (f.Phase == PhaseHouse || f.Phase == PhaseHouseReveal) {
			items = append(items, fightJSON(f))
		}
		return len(items) >= 50
	})
	return "[" + strings.Join(items, ",") + "]"
}

// ProfileJSON returns a player's record.
func ProfileJSON(a address) string {
	v := profiles.Get(string(a))
	ok := v != nil
	if !ok {
		return "null"
	}
	p := v.(*Profile)
	cl := []string{}
	for _, c := range p.Cleared {
		cl = append(cl, q(c))
	}
	return "{" + strings.Join([]string{
		kv("address", q(string(p.Addr))), kv("name", q(p.Name)), kv("xp", i64(p.XP)),
		kv("bossWins", strconv.Itoa(p.BossWins)), kv("bossLosses", strconv.Itoa(p.BossLosses)),
		kv("duelWins", strconv.Itoa(p.DuelWins)), kv("duelLosses", strconv.Itoa(p.DuelLosses)),
		kv("earned", i64(p.Earned)), kv("cleared", "["+strings.Join(cl, ",")+"]"), kv("goldenHat", strconv.FormatBool(p.GoldenHat)),
		kv("class", q(p.Class.String())), kv("equipped", q(p.Equipped.String())), kv("charms", "["+strings.Join(charmNames(p), ",")+"]"),
	}, ",") + "}"
}

func fightJSON(f *Fight) string {
	hist := []string{}
	for _, r := range f.History {
		hist = append(hist, "{"+strings.Join([]string{
			kv("n", strconv.Itoa(r.N)), kv("a", q(r.Moves[0].String())), kv("b", q(r.Moves[1].String())),
			kv("text", q(r.Out.Text)), kv("hpA", i64(r.HP[0])), kv("hpB", i64(r.HP[1])),
		}, ",")+"}")
	}
	playerMove := ""
	if f.Boss && f.Phase == PhaseHouseReveal {
		playerMove = f.Moves[0].String()
	}
	return "{" + strings.Join([]string{
		kv("id", strconv.Itoa(f.ID)), kv("boss", strconv.FormatBool(f.Boss)), kv("stage", q(f.Stage)),
		kv("a", q(string(f.Players[0]))), kv("b", q(string(f.Players[1]))),
		kv("hpA", i64(f.HP[0])), kv("hpB", i64(f.HP[1])), kv("maxA", i64(f.MaxHP[0])), kv("maxB", i64(f.MaxHP[1])),
		kv("powA", i64(f.Pow[0])), kv("powB", i64(f.Pow[1])), kv("stake", i64(f.Stake)),
		kv("classA", q(f.Fighters[0].Class.String())), kv("classB", q(f.Fighters[1].Class.String())),
		kv("charmA", q(f.Fighters[0].Charm.String())), kv("charmB", q(f.Fighters[1].Charm.String())),
		kv("phase", q(f.Phase)), kv("round", strconv.Itoa(f.Round)),
		kv("actedA", strconv.FormatBool(f.Acted[0])), kv("actedB", strconv.FormatBool(f.Acted[1])),
		kv("deadline", i64(f.Deadline)), kv("winner", strconv.Itoa(f.Winner)), kv("reason", q(f.EndReason)),
		kv("clockA", i64(clockLeft(f, 0))), kv("clockB", i64(clockLeft(f, 1))),
		kv("runningA", strconv.FormatBool(f.Running[0])), kv("runningB", strconv.FormatBool(f.Running[1])),
		kv("outA", strconv.FormatBool(outOfTime(f, 0))), kv("outB", strconv.FormatBool(outOfTime(f, 1))),
		kv("now", i64(now())),
		kv("playerMove", q(playerMove)), kv("history", "["+strings.Join(hist, ",")+"]"),
	}, ",") + "}"
}

/* ---------------- small helpers ---------------- */

func nameOf(a address) string {
	if a == address("") {
		return "(waiting)"
	}
	if a == house {
		return "The House"
	}
	if v := profiles.Get(string(a)); v != nil {
		if n := v.(*Profile).Name; n != "" {
			return n
		}
	}
	s := string(a)
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func fighterText(f *Fight, side int) string {
	if f.Players[side] == address("") {
		return ""
	}
	if f.Boss && side == 1 {
		return "boss"
	}
	fr := f.Fighters[side]
	t := fr.Class.String()
	if fr.Charm != 0 {
		t += " · " + fr.Charm.String()
	}
	return t
}

func charmNames(p *Profile) []string {
	out := []string{}
	for _, c := range p.Charms {
		out = append(out, q(c.String()))
	}
	return out
}

func charmList(p *Profile) string {
	if len(p.Charms) == 0 {
		return "none yet"
	}
	names := []string{}
	for _, c := range p.Charms {
		names = append(names, c.String())
	}
	return strings.Join(names, ", ")
}

func resultText(f *Fight) string {
	if f.Phase == PhaseCancelled {
		return "cancelled"
	}
	switch f.Winner {
	case 0, 1:
		return nameOf(f.Players[f.Winner]) + " wins (" + f.EndReason + ")"
	case 2:
		return "draw (" + f.EndReason + ")"
	}
	return "in progress"
}

func phaseText(f *Fight) string {
	switch f.Phase {
	case PhaseOpen:
		return "waiting for an opponent"
	case PhaseCommit:
		return "both fighters seal a move"
	case PhaseReveal:
		return "both fighters open their seals"
	case PhaseHouse:
		return "the house is sealing the boss's move"
	case PhasePlayer:
		return "boss move sealed, " + nameOf(f.Players[0]) + " to play"
	case PhaseHouseReveal:
		return "the house is opening its seal"
	}
	return f.Phase
}

func clockText(f *Fight, side int) string {
	if f.Boss && side == 1 {
		return "no clock"
	}
	left := clockLeft(f, side)
	t := strconv.FormatInt(left/60, 10) + ":" + strconv.FormatInt(left%60+100, 10)[1:]
	if f.Running[side] {
		t += " (running)"
	}
	return t
}

func bar(hp, max int64) string {
	if max <= 0 {
		return ""
	}
	n := int(hp * 10 / max)
	return strings.Repeat("█", n) + strings.Repeat("░", 10-n)
}

func topProfiles(n int) []*Profile {
	all := []*Profile{}
	profiles.Iterate("", "", func(_ string, v any) bool {
		all = append(all, v.(*Profile))
		return false
	})
	// simple insertion sort by XP, highest first
	for i := 1; i < len(all); i++ {
		for j := i; j > 0 && all[j].XP > all[j-1].XP; j-- {
			all[j], all[j-1] = all[j-1], all[j]
		}
	}
	if len(all) > n {
		all = all[:n]
	}
	return all
}

func gnot(ugnot int64) string {
	neg := ugnot < 0
	if neg {
		ugnot = -ugnot
	}
	whole, frac := ugnot/1_000_000, ugnot%1_000_000
	s := i64(whole)
	if frac != 0 {
		f := strconv.FormatInt(frac+1_000_000, 10)[1:]
		s += "." + strings.TrimRight(f, "0")
	}
	if neg {
		s = "-" + s
	}
	return s + " GNOT"
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }

func kv(k, v string) string { return q(k) + ":" + v }

func q(s string) string {
	s = strings.ReplaceAll(s, "\\", "\\\\")
	s = strings.ReplaceAll(s, "\"", "\\\"")
	return "\"" + s + "\""
}
