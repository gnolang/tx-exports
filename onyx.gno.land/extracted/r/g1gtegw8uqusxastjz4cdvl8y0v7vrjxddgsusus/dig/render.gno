package dig

import (
	"strconv"
	"strings"

	"gno.land/p/g1gtegw8uqusxastjz4cdvl8y0v7vrjxddgsusus/minefield"
)

func gnot(u int64) string {
	whole := u / 1_000_000
	frac := u % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(f, "0") + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:8] + "…" + s[len(s)-4:]
	}
	return s
}

func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "":
		return renderHome()
	case parts[0] == "day" && len(parts) == 2:
		return renderDay(parts[1])
	case parts[0] == "race" && len(parts) == 2:
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "bad race id"
		}
		return renderRace(id)
	case parts[0] == "portal" && len(parts) == 2:
		id, err := strconv.Atoi(parts[1])
		if err != nil || id < 1 || id > PortalSupply {
			return "bad Portal id"
		}
		return renderPortal(id)
	case parts[0] == "player" && len(parts) == 2:
		return renderPlayer(address(parts[1]))
	}
	return "404"
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Dig\n\nA daily Minesweeper on 500 Portals. Clear today's Challenge fastest to win SHARD. 100 SHARD redeems a Portal.\n\n")
	d := getDay(today())
	if d == nil {
		sb.WriteString("Today's board is not posted yet.\n\n")
	} else {
		sb.WriteString(renderDaySummary(d))
	}
	sb.WriteString("\n## Recent days\n\n")
	n := 0
	days.ReverseIterate("", "", func(k string, v any) bool {
		dd := v.(*Day)
		state := "sealed"
		if dd.Secret != "" {
			state = "revealed"
		}
		sb.WriteString("- [" + k + "](:day/" + k + ") Portal #" + strconv.Itoa(dd.Portal) + ", " + strconv.Itoa(len(dd.Runs)) + " players, " + state + "\n")
		n++
		return n >= 7
	})
	sb.WriteString("\n## Open races\n\n")
	m := 0
	races.ReverseIterate("", "", func(k string, v any) bool {
		r := v.(*Race)
		if r.State == RaceSettled {
			return false
		}
		sb.WriteString("- [Race " + k + "](:race/" + k + ") on Portal #" + strconv.Itoa(r.Portal) + ", stake " + gnot(r.Stake) + ", " + r.State + "\n")
		m++
		return m >= 10
	})
	if m == 0 {
		sb.WriteString("None right now.\n")
	}
	sb.WriteString("\n## Tokens\n\n- SHARD supply: " + strconv.FormatInt(Shard.TotalSupply(), 10) + "\n- Portals minted: " + strconv.FormatInt(Portals.TotalSupply(), 10) + " of 500\n")
	return sb.String()
}

func renderDaySummary(d *Day) string {
	var sb strings.Builder
	sb.WriteString("## " + d.Date + "\n\n")
	sb.WriteString("- Fingerprint: `" + d.Commit + "`\n")
	sb.WriteString("- Unlocks at drand round " + strconv.FormatInt(d.DrandRound, 10) + "\n")
	if d.Random == "" {
		sb.WriteString("- Play opens once drand round " + strconv.FormatInt(d.RandRound, 10) + " is posted\n")
	} else {
		sb.WriteString("- drand round " + strconv.FormatInt(d.RandRound, 10) + ": `" + d.Random + "`\n")
		sb.WriteString("- Challenge Portal: [#" + strconv.Itoa(d.Portal) + "](:portal/" + strconv.Itoa(d.Portal) + ")\n")
	}
	if d.Secret != "" {
		sb.WriteString("- Secret: `" + d.Secret + "` (matches the fingerprint)\n")
	}
	if len(d.Fraud) > 0 {
		sb.WriteString("- **False answers proven: " + strconv.Itoa(len(d.Fraud)) + "**\n")
	}
	sb.WriteString("- Players: " + strconv.Itoa(len(d.Runs)) + "\n")
	return sb.String()
}

func renderDay(date string) string {
	d := getDay(date)
	if d == nil {
		return "No game on " + date
	}
	var sb strings.Builder
	sb.WriteString("# Dig, " + date + "\n\n" + renderDaySummary(d))
	if d.Secret == "" {
		sb.WriteString("\nResults show once the secret is revealed after midnight UTC.\n")
		return sb.String()
	}
	sb.WriteString("\n## Leaderboard\n\n| Place | Player | Time | SHARD |\n|---|---|---|---|\n")
	for i, r := range leaderboard(date) {
		prize := "-"
		if d.Awarded && i < len(Prizes) {
			prize = strconv.FormatInt(Prizes[i], 10)
		}
		sb.WriteString("| " + strconv.Itoa(i+1) + " | " + short(r.Player) + " | " + strconv.FormatInt(r.Seconds, 10) + "s | " + prize + " |\n")
	}
	if !d.Awarded {
		sb.WriteString("\nNot every run is replayed yet. AwardDay replays them and pays SHARD.\n")
	}
	for _, f := range d.Fraud {
		sb.WriteString("\nFalse answer proof: `" + f + "`\n")
	}
	return sb.String()
}

func renderRace(id int) string {
	v := races.Get(strconv.Itoa(id))
	if v == nil {
		return "No such race"
	}
	r := v.(*Race)
	var sb strings.Builder
	sb.WriteString("# Race " + strconv.Itoa(id) + "\n\n- Day: " + r.Date + "\n- Portal: #" + strconv.Itoa(r.Portal) + "\n- Stake: " + gnot(r.Stake) + " each\n- State: " + r.State + "\n")
	for s := 0; s < 2; s++ {
		name := "(waiting)"
		if r.Players[s] != "" {
			name = short(r.Players[s])
		}
		line := "- Side " + strconv.Itoa(s) + ": " + name + ", backed with " + gnot(r.BackPot[s])
		if run := r.Runs[s]; run != nil {
			if run.Verified {
				line += ", " + run.Status + " in " + strconv.FormatInt(run.Seconds, 10) + "s"
			} else if run.Submitted {
				line += ", finished in " + strconv.FormatInt(run.Seconds, 10) + "s (not replayed yet)"
			} else {
				line += ", playing"
			}
		}
		sb.WriteString(line + "\n")
	}
	if r.Result != "" {
		sb.WriteString("- Result: " + r.Result + "\n")
	}
	if r.Cut > 0 {
		sb.WriteString("- Treasury cut: " + gnot(r.Cut) + "\n")
	}
	return sb.String()
}

func renderPortal(id int) string {
	t := traitsOf(id)
	sz := minefield.Tiers[t.Tier]
	var sb strings.Builder
	sb.WriteString("# Portal #" + strconv.Itoa(id) + "\n\n- Tier: " + minefield.TierNames[t.Tier] + " (" + strconv.Itoa(sz.Cols) + " by " + strconv.Itoa(sz.Rows) + ", " + strconv.Itoa(sz.Mines) + " mines)\n")
	switch t.Core {
	case 2:
		sb.WriteString("- Core: a bright core lights one safe tile and keeps the tiles around it clear\n")
	case 1:
		sb.WriteString("- Core: lights one safe tile before you start\n")
	}
	if t.Shield {
		sb.WriteString("- Frame: takes one hit for you\n")
	}
	if t.Sigil {
		sb.WriteString("- Sigil: flags one real mine for you\n")
	}
	if a, ok := portalOwner(id); ok {
		sb.WriteString("- Owner: " + a.String() + "\n")
	} else if p := PortalPrice(id); p > 0 {
		sb.WriteString("- For sale: " + gnot(p) + "\n")
	}
	return sb.String()
}

func renderPlayer(a address) string {
	n, _ := Portals.BalanceOf(a)
	return "# " + a.String() + "\n\n- SHARD: " + strconv.FormatInt(Shard.BalanceOf(a), 10) + "\n- Portals: " + strconv.FormatInt(n, 10) + "\n"
}
