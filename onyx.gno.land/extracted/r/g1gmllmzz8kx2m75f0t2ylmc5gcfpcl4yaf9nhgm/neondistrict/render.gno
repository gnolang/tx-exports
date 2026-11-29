package neondistrict

import (
	"strconv"
	"strings"

	"gno.land/p/nt/grc721/v0"

	nl "gno.land/p/g1gmllmzz8kx2m75f0t2ylmc5gcfpcl4yaf9nhgm/neonlib"
)

var crewEmoji = []string{"🟪", "🟦", "🟨", "🟩", "🟧", "🟥", "🟫"}

func tx(fn string, args ...string) string {
	s := webPath + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		s += "&" + args[i] + "=" + args[i+1]
	}
	return s
}

func page(p string) string { return webPath + ":" + p }

func link(label, url string) string { return "[" + label + "](" + url + ")" }

func ownerBadge(owner address) string {
	if owner == "" {
		return "⬛"
	}
	cid := ownerCrew(owner)
	if cid == 0 {
		return "⬜"
	}
	return crewEmoji[(cid-1)%len(crewEmoji)]
}

func playerName(a address) string {
	if p := getPlayer(a); p != nil {
		return p.Name
	}
	return shortAddr(a)
}

func starsStr(n int) string {
	return strings.Repeat("★", n) + strings.Repeat("☆", 5-n)
}

func dur(sec int64) string {
	if sec <= 0 {
		return "ready"
	}
	if sec < 60 {
		return i64(sec) + "s"
	}
	return i64(sec/60) + "m" + i64(sec%60) + "s"
}

// Render renders the game for gnoweb. Paths:
//
//	""                home: map, leaderboard, jobs, feed
//	"district/<id>"   one district with actions
//	"player/<addr>"   a player's profile and garage
//	"crew/<id>"       a crew
//	"crews"           all crews
//	"car/<id>"        one car NFT
//	"rules"           how to play
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "rules":
		return renderRules()
	case path == "crews":
		return renderCrews()
	case len(parts) == 2 && parts[0] == "district":
		id, err := strconv.Atoi(parts[1])
		if err != nil || !nl.ValidDistrict(id) {
			return "# 404\nNo such district."
		}
		return renderDistrict(id)
	case len(parts) == 2 && parts[0] == "player":
		return renderPlayer(address(parts[1]))
	case len(parts) == 2 && parts[0] == "crew":
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# 404"
		}
		return renderCrew(id)
	case len(parts) == 2 && parts[0] == "car":
		return renderCar(parts[1])
	}
	return "# 404\nUnknown page. " + link("Back to the city", webPath)
}

func renderHome() string {
	t := now()
	var b strings.Builder
	b.WriteString("# 🌃 NEON DISTRICT\n\n")
	b.WriteString("*A GTA-style on-chain city. Run heists, steal cars, claim turf, build a crew. Testnet only: NEON has no real value.*\n\n")
	if paused {
		b.WriteString("> 🚨 **LOCKDOWN**: the game is paused by the admin.\n\n")
	}
	b.WriteString("**" + itoa(players.Size()) + "** players · **" + itoa(carInfos.Size()) + "** cars · **" + itoa(crews.Size()) + "** crews · NEON supply **" + i64(NEON.TotalSupply()) + "**\n\n")
	b.WriteString("▶ " + link("Join the game", tx("Register", "name", "")) + " · " + link("Rules", page("rules")) + " · " + link("Crews", page("crews")) + " · " + link("Collect turf income", tx("CollectTurf")) + "\n\n")

	b.WriteString("## 🗺️ The City\n\n")
	b.WriteString("⬛ unclaimed · ⬜ solo · 🟪🟦🟨🟩🟧🟥 crews · ★ tier\n\n")
	b.WriteString("| | A | B | C | D | E | F |\n|---|---|---|---|---|---|---|\n")
	for r := 0; r < nl.Grid; r++ {
		b.WriteString("| **" + itoa(r+1) + "** |")
		for c := 0; c < nl.Grid; c++ {
			id := r*nl.Grid + c
			d := districts[id]
			b.WriteString(" " + ownerBadge(d.Owner) + " " + link(nl.DistrictName(id), page("district/"+itoa(id))) + " " + strings.Repeat("★", nl.Tier(id)) + " |")
		}
		b.WriteString("\n")
	}

	b.WriteString("\n## 💰 Jobs\n\n| Job | Base odds | Payout | Heat | Cooldown | |\n|---|---|---|---|---|---|\n")
	for i := 0; i < nl.NumJobs(); i++ {
		j, _ := nl.GetJob(i)
		car := ""
		if j.NeedsCar {
			car = " 🚗"
		}
		b.WriteString("| " + j.Name + car + " | " + itoa(j.Base) + "% | " + i64(j.MinPay) + "-" + i64(j.MaxPay) + " | +" + itoa(j.Heat) + " | " + dur(j.Cooldown) + " | " + link("Run", tx("RunHeist", "job", itoa(i))) + " |\n")
	}
	b.WriteString("\n🚗 " + link("Steal a car", tx("StealCar")) + " · 🔧 " + link("Craft a car ("+i64(nl.CraftCost)+" NEON)", tx("CraftCar")) + " · 👮 " + link("Bribe the cops", tx("Bribe", "points", "100")) + "\n\n")

	b.WriteString("## 🏆 Leaderboard\n\n| # | Player | Rep | Turf | Wanted |\n|---|---|---|---|---|\n")
	for i, a := range top {
		p := getPlayer(a)
		if p == nil {
			continue
		}
		b.WriteString("| " + itoa(i+1) + " | " + link(p.Name, page("player/"+a.String())) + " | " + i64(p.Rep) + " | " + itoa(p.Turf) + " | " + starsStr(p.stars(t)) + " |\n")
	}
	if len(top) == 0 {
		b.WriteString("| - | *nobody yet, be the first* | | | |\n")
	}

	b.WriteString("\n## 📡 Police scanner\n\n")
	if len(events) == 0 {
		b.WriteString("*quiet night...*\n")
	}
	for i := len(events) - 1; i >= 0; i-- {
		b.WriteString("- `" + dur(t-events[i].T) + " ago` " + events[i].Msg + "\n")
	}
	b.WriteString("\n---\n*Randomness is derived from public chain data: fine for a testnet game, not for real stakes.*\n")
	return b.String()
}

func renderDistrict(id int) string {
	t := now()
	d := districts[id]
	tier := nl.Tier(id)
	var b strings.Builder
	b.WriteString("# " + ownerBadge(d.Owner) + " " + nl.DistrictName(id) + " " + strings.Repeat("★", tier) + "\n\n")
	b.WriteString(link("← city", webPath) + "\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Grid | " + string(rune('A'+id%nl.Grid)) + itoa(id/nl.Grid+1) + " |\n")
	b.WriteString("| Tier | " + itoa(tier) + " (yields " + i64(nl.YieldPerMinute(tier)) + " NEON/min) |\n")
	if d.Owner == "" {
		b.WriteString("| Owner | *unclaimed* |\n| Claim cost | " + i64(nl.ClaimCost(tier)) + " NEON |\n\n")
		b.WriteString("▶ " + link("Claim "+nl.DistrictName(id), tx("ClaimTurf", "district", itoa(id))) + "\n")
	} else {
		b.WriteString("| Owner | " + link(playerName(d.Owner), page("player/"+d.Owner.String())) + " |\n")
		if c := getCrew(ownerCrew(d.Owner)); c != nil {
			b.WriteString("| Crew | " + link("["+c.Tag+"] "+c.Name, page("crew/"+itoa(c.ID))) + " |\n")
		}
		b.WriteString("| Defense | " + itoa(DefensePower(d)) + " (fortified " + itoa(d.Defense) + "/" + itoa(nl.MaxDefense) + ") |\n")
		b.WriteString("| Uncollected | " + i64(pending(d, t)) + " NEON |\n| Attack cost | " + i64(nl.AttackCost(tier)) + " NEON, +60 heat |\n\n")
		b.WriteString("▶ " + link("Contest", tx("ContestTurf", "district", itoa(id))) + " · " + link("Fortify (+10 def for 100 NEON)", tx("FortifyTurf", "district", itoa(id), "amount", "100")) + " · " + link("Collect", tx("CollectTurf")) + "\n")
	}
	b.WriteString("\nNeighbours: ")
	for i, n := range nl.Neighbors(id) {
		if i > 0 {
			b.WriteString(" · ")
		}
		b.WriteString(link(nl.DistrictName(n), page("district/"+itoa(n))))
	}
	b.WriteString("\n")
	return b.String()
}

func renderPlayer(a address) string {
	p := getPlayer(a)
	if p == nil {
		return "# Unknown player\n\n" + link("Join the game", tx("Register", "name", "")) + "\n"
	}
	t := now()
	var b strings.Builder
	b.WriteString("# 🕶️ " + p.Name + "\n\n" + link("← city", webPath) + "\n\n`" + a.String() + "`\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| NEON | " + i64(NEON.BalanceOf(a)) + " |\n| Rep | " + i64(p.Rep) + " |\n| Wanted | " + starsStr(p.stars(t)) + " (" + itoa(p.heatAt(t)) + " heat) |\n")
	b.WriteString("| Heists | " + itoa(p.Wins) + " won / " + itoa(p.Fails) + " failed |\n| Turf | " + itoa(p.Turf) + " districts |\n")
	b.WriteString("| Job cooldown | " + dur(p.CooldownUntil-t) + " |\n| Steal cooldown | " + dur(p.StealUntil-t) + " |\n")
	if p.JailUntil > t {
		b.WriteString("| 🚔 Jail | " + dur(p.JailUntil-t) + " |\n")
	}
	if c := getCrew(p.CrewID); c != nil {
		b.WriteString("| Crew | " + link("["+c.Tag+"] "+c.Name, page("crew/"+itoa(c.ID))) + " |\n")
	}
	b.WriteString("\n## 🚗 Garage (" + itoa(len(p.Cars)) + "/" + itoa(MaxGarage) + ")\n\n")
	for _, id := range p.Cars {
		c := getCar(id)
		if c == nil {
			continue
		}
		mark := ""
		if id == p.Car {
			mark = " **(equipped)**"
		}
		b.WriteString("- " + link("#"+id+" "+c.Model, page("car/"+id)) + " SPD " + itoa(c.Speed) + " / ARM " + itoa(c.Armor) + " · " + c.Rarity + mark + " · " + link("equip", tx("EquipCar", "carID", id)) + " · " + link("scrap", tx("ScrapCar", "carID", id)) + "\n")
	}
	if len(p.Invites) > 0 {
		b.WriteString("\n## ✉️ Crew invites\n\n")
		for _, cid := range p.Invites {
			if c := getCrew(cid); c != nil {
				b.WriteString("- [" + c.Tag + "] " + c.Name + " · " + link("join", tx("JoinCrew", "crewID", itoa(cid))) + "\n")
			}
		}
	}
	return b.String()
}

func renderCrews() string {
	var b strings.Builder
	b.WriteString("# 👥 Crews\n\n" + link("← city", webPath) + " · " + link("Found a crew ("+i64(CrewCost)+" NEON)", tx("CreateCrew", "name", "", "tag", "")) + "\n\n")
	b.WriteString("| Tag | Name | Boss | Members | Turf | Rep |\n|---|---|---|---|---|---|\n")
	n := 0
	crews.Iterate("", "", func(_ string, v any) bool {
		c := v.(*Crew)
		boss := getPlayer(c.Boss)
		b.WriteString("| " + crewEmoji[(c.ID-1)%len(crewEmoji)] + " " + c.Tag + " | " + link(c.Name, page("crew/"+itoa(c.ID))) + " | " + playerName(c.Boss) + " | " + itoa(len(c.Members)) + "/" + itoa(MaxCrewMembers) + " | " + itoa(crewTurf(boss)) + " | " + i64(crewRep(c)) + " |\n")
		n++
		return n >= 50 // bounded page
	})
	return b.String()
}

func renderCrew(id int) string {
	c := getCrew(id)
	if c == nil {
		return "# Crew not found\n\n" + link("← crews", page("crews"))
	}
	var b strings.Builder
	b.WriteString("# " + crewEmoji[(c.ID-1)%len(crewEmoji)] + " [" + c.Tag + "] " + c.Name + "\n\n" + link("← crews", page("crews")) + "\n\n")
	b.WriteString("Boss: " + link(playerName(c.Boss), page("player/"+c.Boss.String())) + " · Turf: " + itoa(crewTurf(getPlayer(c.Boss))) + " · Rep: " + i64(crewRep(c)) + "\n\n## Members\n\n")
	for _, m := range c.Members {
		p := getPlayer(m)
		if p == nil {
			continue
		}
		b.WriteString("- " + link(p.Name, page("player/"+m.String())) + " · rep " + i64(p.Rep) + " · turf " + itoa(p.Turf) + "\n")
	}
	b.WriteString("\nBoss tools: " + link("invite", tx("InviteToCrew", "who", "")) + " · " + link("kick", tx("KickFromCrew", "who", "")) + " · Members: " + link("leave", tx("LeaveCrew")) + "\n")
	return b.String()
}

func renderCar(id string) string {
	c := getCar(id)
	if c == nil {
		return "# Car not found"
	}
	owner, _ := Cars.OwnerOf(grc721.TokenID(id))
	return "# 🚗 #" + id + " " + c.Model + "\n\n" + link("← city", webPath) + "\n\n| | |\n|---|---|\n| Rarity | " + c.Rarity + " |\n| Speed | " + strings.Repeat("▰", c.Speed) + strings.Repeat("▱", 10-c.Speed) + " " + itoa(c.Speed) + " |\n| Armor | " + strings.Repeat("▰", c.Armor) + strings.Repeat("▱", 10-c.Armor) + " " + itoa(c.Armor) + " |\n| Owner | " + link(playerName(owner), page("player/"+owner.String())) + " |\n"
}

func renderRules() string {
	return `# 📜 How to play Neon District

` + link("← city", webPath) + `

1. **Join**: call ` + "`Register(name)`" + `. You get 500 NEON starter cash. (Any action auto-registers you too.)
2. **Heists**: ` + "`RunHeist(job)`" + ` with job 0-3. Odds = base + car bonus (speed×2+armor, max +20) + crew turf (max +10) − 8 per wanted star. Success pays NEON and adds heat; failure doubles the heat and fines you.
3. **Wanted level**: 100 heat = 1 star (max 5). Heat decays 10 points/minute of block time. Each star makes cooldowns 25% longer. Fail a job at 4+ stars and you are **BUSTED** (3 min jail). ` + "`Bribe(points)`" + ` costs 3 NEON per point.
4. **Cars** (GRC721 "NDCAR"): ` + "`StealCar()`" + ` (65% − 7/star, adds heat) or ` + "`CraftCar()`" + ` (800 NEON, better stats). Armored Truck and Casino Vault need an equipped car. ` + "`ScrapCar(id)`" + ` pays (speed+armor)×20.
5. **Turf**: ` + "`ClaimTurf(district)`" + ` costs 200×tier. After your first, new turf must border yours or your crew's. Districts yield 2×tier NEON/min (cap 12h) — ` + "`CollectTurf()`" + `. ` + "`ContestTurf(district)`" + ` attacks rivals: odds = 50 + (attack − defense)/4 − 5/star, 10-85%. ` + "`FortifyTurf(district, amount)`" + ` adds 1 defense per 10 NEON.
6. **Crews**: ` + "`CreateCrew(name, tag)`" + ` (1000 NEON, max 5 members). Boss invites with ` + "`InviteToCrew(addr)`" + `, players accept with ` + "`JoinCrew(id)`" + `. Crewmates share turf for adjacency and odds and can't attack each other.

**Randomness**: outcomes come from SHA-256 over chain ID, block height, block time, caller and a nonce. It is predictable to anyone who simulates a block and can be nudged by validators. Randomised actions only accept direct MsgCalls (no scripts that roll and revert). Good enough for a testnet game; never use this for real value.
`
}
