package tactics

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
)

// Render serves the realm's pages:
//
//	""              tavern home: how to play, leaderboard, recent battles
//	"battle/<id>"   animated replay of one battle
//	"player/<id>"   a squad's page (wallet address or house/<slug>)
//	"draft[/list]"  click-to-draft a squad, e.g. draft/bouncer,bard
//	"guide"         the six gnome classes
func Render(path string) string {
	switch {
	case path == "draft":
		return renderDraft("")
	case strings.HasPrefix(path, "draft/"):
		return renderDraft(strings.TrimPrefix(path, "draft/"))
	case path == "":
		return renderHome()
	case strings.HasPrefix(path, "battle/"):
		return renderBattle(strings.TrimPrefix(path, "battle/"))
	case strings.HasPrefix(path, "player/"):
		return renderPlayer(strings.TrimPrefix(path, "player/"))
	case path == "guide":
		return renderGuide()
	}
	return "# Not found\n\n[Back to the tavern](" + link("") + ")\n"
}

func base() string {
	return strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), runtime.ChainDomain())
}

func link(sub string) string {
	if sub == "" {
		return base()
	}
	return base() + ":" + sub
}

func renderHome() string {
	var s strings.Builder
	s.WriteString("# 🍺 Tavern Tactics\n\n")
	s.WriteString("Draft a squad of five tavern gnomes and challenge other squads. Every battle is fought by this realm's code, ")
	s.WriteString("stored on-chain as just its inputs, and replayed here as an animated scene. Same inputs, same fight, every time.\n\n")

	s.WriteString("## How to play\n\n")
	s.WriteString("1. **[Draft your squad](" + link("draft") + ").** Click five gnomes from the [six classes](" + link("guide") + "), front first, then sign it up.\n")
	s.WriteString("2. **Pick a fight.** Challenge a house squad below, or any player on the ladder.\n")
	s.WriteString("3. **Watch the replay** on the battle's page. Winners climb the Elo ladder.\n\n")

	s.WriteString("## 🏠 House squads\n\n")
	s.WriteString("| Squad | Elo | Record | |\n|---|---|---|---|\n")
	players.Iterate("house/", "house0", func(key string, v any) bool {
		p := v.(*Player)
		s.WriteString("| [" + p.Name + "](" + link("player/"+p.ID) + ") | " + itoa(p.Elo) + " | " + record(p) + " | [⚔️ Challenge](" + txlink.Call("Challenge", "opponent", p.ID) + ") |\n")
		return false
	})

	s.WriteString("\n## 🏆 Ladder\n\n")
	top := ranked()
	if len(top) == 0 {
		s.WriteString("No squads yet.\n")
	} else {
		s.WriteString("| # | Squad | Elo | Record | |\n|---|---|---|---|---|\n")
		for i, p := range top {
			if i == leaderboardSize {
				break
			}
			medal := itoa(i + 1)
			switch i {
			case 0:
				medal = "🥇"
			case 1:
				medal = "🥈"
			case 2:
				medal = "🥉"
			}
			s.WriteString("| " + medal + " | [" + p.Name + "](" + link("player/"+p.ID) + ")" + houseTag(p) + " | " + itoa(p.Elo) + " | " + record(p) + " | [⚔️ Challenge](" + txlink.Call("Challenge", "opponent", p.ID) + ") |\n")
		}
	}

	s.WriteString("\n## 📜 Recent battles\n\n")
	if len(battles) == 0 {
		s.WriteString("No battles yet. Be the first to start a brawl.\n")
	}
	for i := len(battles) - 1; i >= 0 && i >= len(battles)-recentBattles; i-- {
		s.WriteString("- " + battleLine(battles[i]) + "\n")
	}
	s.WriteString("\n---\n[Class guide](" + link("guide") + ") · " + itoa(players.Size()) + " squads · " + itoa(len(battles)) + " battles fought\n")
	return s.String()
}

func renderBattle(idStr string) string {
	id, err := strconv.Atoi(idStr)
	if err != nil || id < 1 || id > len(battles) {
		return "# Battle not found\n\n[Back to the tavern](" + link("") + ")\n"
	}
	b := battles[id-1]
	res := replay(b)
	var s strings.Builder
	s.WriteString("# ⚔️ Battle #" + itoa(b.ID) + "\n\n")
	s.WriteString("**" + b.NameA + "** challenged **" + b.NameB + "** at block " + strconv.FormatInt(b.Height, 10) + ".\n\n")
	svg := battleSVG(b.SquadA, b.SquadB, res, "Battle #"+itoa(b.ID), b.NameA, b.NameB)
	s.WriteString("![Battle replay](" + dataURI(svg) + ")\n\n")
	winner := b.NameA
	if b.Winner == 1 {
		winner = b.NameB
	}
	s.WriteString("**" + winner + " won** in " + itoa(b.Rounds) + " rounds.\n\n")
	s.WriteString("- ⚔️ **Challenger** [" + b.NameA + "](" + link("player/"+b.A) + "): " + lineup(b.SquadA) + " · Elo " + itoa(b.EloBefore[0]) + " → " + itoa(b.EloBefore[0]+b.EloDelta[0]) + " (" + signed(b.EloDelta[0]) + ")\n")
	s.WriteString("- 🛡️ **Defender** [" + b.NameB + "](" + link("player/"+b.B) + "): " + lineup(b.SquadB) + " · Elo " + itoa(b.EloBefore[1]) + " → " + itoa(b.EloBefore[1]+b.EloDelta[1]) + " (" + signed(b.EloDelta[1]) + ")\n\n")
	s.WriteString("### Highlights\n\n")
	for _, line := range highlights(b, res) {
		s.WriteString("- " + line + "\n")
	}
	s.WriteString("\nVerify it yourself: the replay is `Fight(squadA, squadB, seed)` with seed `" + b.Seed + "`.\n\n")
	s.WriteString("[⚔️ Rematch](" + txlink.Call("Challenge", "opponent", b.B) + ") · [Back to the tavern](" + link("") + ")\n")
	return s.String()
}

func renderPlayer(id string) string {
	p := getPlayer(id)
	if p == nil {
		return "# Squad not found\n\n[Back to the tavern](" + link("") + ")\n"
	}
	var s strings.Builder
	s.WriteString("# " + p.Name + houseTag(p) + "\n\n")
	s.WriteString("![Squad](" + dataURI(squadSVG(p.Squad, "")) + ")\n\n")
	s.WriteString("**Elo " + itoa(p.Elo) + "** · " + record(p) + " · front to back: " + lineup(p.Squad) + "\n\n")
	s.WriteString("[⚔️ Challenge this squad](" + txlink.Call("Challenge", "opponent", p.ID) + ")\n\n")
	if len(p.Battles) > 0 {
		s.WriteString("## Recent battles\n\n")
		for i := len(p.Battles) - 1; i >= 0 && i >= len(p.Battles)-recentBattles; i-- {
			s.WriteString("- " + battleLine(battles[p.Battles[i]-1]) + "\n")
		}
	}
	s.WriteString("\n[Back to the tavern](" + link("") + ")\n")
	return s.String()
}

// renderDraft builds a squad one click at a time. The picks so far live in the path,
// so the whole drafting flow works with plain links and no wallet until the last step.
func renderDraft(list string) string {
	var picked []int
	count := make([]int, len(classes))
	if list != "" {
		for _, k := range strings.Split(list, ",") {
			c := classIndex(k)
			if c < 0 || len(picked) == squadSize || count[c] == maxSameClass {
				return renderDraft("") // bad or overlong path: start over
			}
			count[c]++
			picked = append(picked, c)
		}
	}
	keys := make([]string, len(picked))
	for i, c := range picked {
		keys[i] = classes[c].Key
	}
	cur := strings.Join(keys, ",")

	var s strings.Builder
	s.WriteString("# 🍺 Draft your squad\n\n")
	if len(picked) < squadSize {
		s.WriteString("Click a gnome to add it. The first one you pick stands at the front. **" + itoa(len(picked)) + " / 5 picked.**\n\n")
	} else {
		s.WriteString("**Your squad is ready!** Front gnome on the right.\n\n")
	}
	if len(picked) > 0 {
		s.WriteString("![Your squad](" + dataURI(squadSVG(picked, "")) + ")\n\n")
		undo := link("draft")
		if len(keys) > 1 {
			undo = link("draft/" + strings.Join(keys[:len(keys)-1], ","))
		}
		s.WriteString("[↩️ Undo](" + undo + ") · [✖️ Start over](" + link("draft") + ")\n\n")
	}
	if len(picked) == squadSize {
		s.WriteString("### [✍️ Sign up this squad](" + txlink.Call("SetSquad", "name", "My Squad", "squad", cur) + ")\n\n")
		s.WriteString("Rename it on the next page, sign with your wallet, then [pick a fight](" + link("") + ").\n")
		return s.String()
	}
	s.WriteString("| | | |\n|---|---|---|\n")
	for i, c := range classes {
		full := count[i] >= maxSameClass
		card := "![" + c.Name + "](" + dataURI(gnomeCard(i, full)) + ")"
		cell := card
		if !full {
			next := c.Key
			if cur != "" {
				next = cur + "," + c.Key
			}
			cell = "[" + card + "](" + link("draft/"+next) + ")"
		}
		if i%3 == 0 {
			s.WriteString("|")
		}
		s.WriteString(" " + cell + "<br>" + itoa(c.HP) + " HP · " + itoa(c.ATK) + " ATK · " + itoa(c.SPD) + " SPD |")
		if i%3 == 2 {
			s.WriteString("\n")
		}
	}
	s.WriteString("\n[What does each gnome do?](" + link("guide") + ")\n")
	return s.String()
}

func classIndex(key string) int {
	for i, c := range classes {
		if c.Key == strings.ToLower(strings.TrimSpace(key)) {
			return i
		}
	}
	return -1
}

func renderGuide() string {
	var s strings.Builder
	s.WriteString("# 📖 The gnomes\n\n")
	s.WriteString("A squad is five gnomes, at most two of each class. The first gnome you list stands at the front. ")
	s.WriteString("Each round, every gnome acts once, fastest first.\n\n")
	all := []int{clsBouncer, clsBrawler, clsDartsman, clsBrewer, clsBard, clsPickpocket}
	s.WriteString("![The six classes](" + dataURI(squadSVG(all, "")) + ")\n\n")
	s.WriteString("| Gnome | Role | HP | ATK | Speed | Ability |\n|---|---|---|---|---|---|\n")
	for _, c := range classes {
		s.WriteString("| **" + c.Name + "** (`" + c.Key + "`) | " + c.Role + " | " + itoa(c.HP) + " | " + itoa(c.ATK) + " | " + itoa(c.SPD) + " | " + c.Blurb + " |\n")
	}
	s.WriteString("\nHits deal ATK ±2, with a 12% chance of a critical hit for 1.5× damage. ")
	s.WriteString("A battle lasts at most " + itoa(maxRounds) + " rounds; if both squads still stand, the one with more total HP percent wins, and ties go to the defender.\n\n")
	s.WriteString("[Back to the tavern](" + link("") + ")\n")
	return s.String()
}

func highlights(b *Battle, res Result) []string {
	name := func(side, slot int) string {
		sq := b.SquadA
		owner := b.NameA
		if side == 1 {
			sq = b.SquadB
			owner = b.NameB
		}
		return owner + "'s " + classes[sq[slot]].Name
	}
	var out []string
	round := 0
	for _, e := range res.Events {
		switch e.Kind {
		case evRound:
			round = e.Amount
		case evAttack:
			if e.Crit {
				out = append(out, "Round "+itoa(round)+": 💥 "+name(e.Side, e.Slot)+" lands a critical hit for "+itoa(e.Amount)+".")
			}
		case evDeath:
			out = append(out, "Round "+itoa(round)+": 💤 "+name(e.Side, e.Slot)+" is out cold.")
		}
	}
	if len(out) > 12 {
		out = out[:12]
	}
	return out
}

func battleLine(b *Battle) string {
	w, l := b.NameA, b.NameB
	if b.Winner == 1 {
		w, l = l, w
	}
	return "[Battle #" + itoa(b.ID) + "](" + link("battle/"+itoa(b.ID)) + "): **" + w + "** beat " + l + " in " + itoa(b.Rounds) + " rounds"
}

// ranked returns all squads by Elo, highest first.
func ranked() []*Player {
	var all []*Player
	players.Iterate("", "", func(_ string, v any) bool {
		all = append(all, v.(*Player))
		return false
	})
	for i := 1; i < len(all); i++ {
		for j := i; j > 0 && all[j].Elo > all[j-1].Elo; j-- {
			all[j], all[j-1] = all[j-1], all[j]
		}
	}
	return all
}

func lineup(sq []int) string {
	names := make([]string, len(sq))
	for i, c := range sq {
		names[i] = classes[c].Name
	}
	return strings.Join(names, " · ")
}

func record(p *Player) string {
	return itoa(p.Wins) + "W " + itoa(p.Losses) + "L"
}

func houseTag(p *Player) string {
	if p.House {
		return " 🏠"
	}
	return ""
}

func signed(v int) string {
	if v > 0 {
		return "+" + itoa(v)
	}
	return itoa(v)
}
