package dailygrind

import (
	"bytes"
	"strconv"
	"strings"
	"time"
)

// baseURL is this realm's gnoweb path. The deploy copy of this realm
// updates it (and gnomod.toml) to the deployed address path.
const baseURL = "/r/g13v0akxftts4jk0cq55ch4u6yp3hyzn89h4xv7j/dailygrind"

// realmPkgPath is used in the gnokey example on the help page.
const realmPkgPath = "gno.land/r/g13v0akxftts4jk0cq55ch4u6yp3hyzn89h4xv7j/dailygrind"

// Render is the realm's gnoweb page. Paths:
//
//	""           -> the leaderboard
//	"u/<addr>"   -> one grinder's page
//	"help"       -> how the grind works
//
// Render never panics on user input.
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "help":
		return renderHelp()
	case strings.HasPrefix(path, "u/"):
		return renderUser(address(strings.TrimPrefix(path, "u/")))
	default:
		return "# Not found\n\nThat page is not on the board. Head back to the [Daily Grind](" + baseURL + ").\n"
	}
}

// leaderboard returns a copy of the records sorted for display:
// effective streak desc, longest streak desc, total check-ins desc,
// address asc (deterministic tie-break). Stored order is untouched.
func leaderboard(today int64) []*Record {
	out := make([]*Record, len(records))
	copy(out, records)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && ranksBefore(out[j], out[j-1], today); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func ranksBefore(a, b *Record, today int64) bool {
	ea, eb := effectiveStreak(a, today), effectiveStreak(b, today)
	if ea != eb {
		return ea > eb
	}
	if a.LongestStreak != b.LongestStreak {
		return a.LongestStreak > b.LongestStreak
	}
	if a.TotalCheckIns != b.TotalCheckIns {
		return a.TotalCheckIns > b.TotalCheckIns
	}
	return a.Address.String() < b.Address.String()
}

func renderHome() string {
	today := todayNumber()
	var b bytes.Buffer
	b.WriteString("# Daily Grind\n\n")
	b.WriteString("*One check-in a day. Miss a day, the streak breaks. Every streak below lives on-chain.*\n\n")

	grinders, total := GetCounts()
	b.WriteString("**Today (UTC):** " + time.Now().UTC().Format("2006-01-02") +
		" · **Grinders:** " + strconv.Itoa(grinders) +
		" · **Total check-ins:** " + strconv.Itoa(total) + "\n\n")

	if grinders == 0 {
		b.WriteString("Nobody has checked in yet — be the first grinder.\n\n")
	} else {
		b.WriteString("## Leaderboard\n\n")
		b.WriteString("| # | Grinder | Streak | Longest | Check-ins | Last check-in |\n|---|---|---|---|---|---|\n")
		for i, r := range leaderboard(today) {
			eff := effectiveStreak(r, today)
			streak := strconv.Itoa(eff)
			if eff == 0 {
				streak = "0 (broken)"
			}
			b.WriteString("| " + strconv.Itoa(i+1) +
				" | [" + r.Address.String() + "](" + baseURL + ":u/" + r.Address.String() + ")" +
				" | " + streak +
				" | " + strconv.Itoa(r.LongestStreak) +
				" | " + strconv.Itoa(r.TotalCheckIns) +
				" | " + lastCheckInLabel(r, today) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("### Join the grind\n\n")
	b.WriteString("See the [help page](" + baseURL + ":help) for the exact `gnokey` command to check in.\n")
	return b.String()
}

func renderUser(addr address) string {
	today := todayNumber()
	r := findRecord(addr)
	if r == nil {
		return "# " + addr.String() + "\n\nThis address has not joined the grind yet. " +
			"One check-in starts a streak — see the [help page](" + baseURL + ":help).\n"
	}
	var b bytes.Buffer
	b.WriteString("# Grinder " + addr.String() + "\n\n")
	b.WriteString("**Current streak:** " + strconv.Itoa(effectiveStreak(r, today)) + "\n\n")
	b.WriteString("**Longest streak:** " + strconv.Itoa(r.LongestStreak) + "\n\n")
	b.WriteString("**Total check-ins:** " + strconv.Itoa(r.TotalCheckIns) + "\n\n")
	b.WriteString("**First check-in:** day " + strconv.FormatInt(r.FirstDay, 10) + "\n\n")
	b.WriteString("**Last check-in:** " + lastCheckInLabel(r, today) + "\n\n")
	if r.LastDay == today {
		b.WriteString("Checked in today: **yes** ✅\n")
	} else {
		b.WriteString("Checked in today: **not yet**\n")
	}
	return b.String()
}

func renderHelp() string {
	var b bytes.Buffer
	b.WriteString("# How Daily Grind works\n\n")
	b.WriteString("Check in once a day to build a streak. Check in on consecutive days and the streak grows; ")
	b.WriteString("miss a day and it breaks back to zero. Your longest streak and total check-ins are kept forever.\n\n")
	b.WriteString("**Days are UTC days**, counted from the block time — the same day boundary for every grinder, stated openly. ")
	b.WriteString("A check-in cannot be backdated: it is stamped with the day of the block that carries it.\n\n")
	b.WriteString("## Check in (testnet Onyx)\n\n")
	b.WriteString("```\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + realmPkgPath + "\" -func \"CheckIn\" \\\n")
	b.WriteString("  -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 \\\n")
	b.WriteString("  -remote https://rpc.latest.testnets.gno.land:443 <your-key>\n")
	b.WriteString("```\n")
	return b.String()
}

func lastCheckInLabel(r *Record, today int64) string {
	switch {
	case r.LastDay == today:
		return "today"
	case r.LastDay == today-1:
		return "yesterday"
	default:
		return strconv.FormatInt(today-r.LastDay, 10) + " days ago"
	}
}
