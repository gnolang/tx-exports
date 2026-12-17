package tavernregulars

import (
	"bytes"
	"time"

	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// RealmPath is this realm's path on gnoweb. It is set to the deployed
// path (r/<deployer>/tavernregulars) at deploy time.
const RealmPath = "/r/g1n2n87499qyzs4c0r2rdfqr4ll08adrjkjvzu28/tavernregulars"

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", homeHandler)
	router.HandleFunc("board", boardHandler)
	router.HandleFunc("u/{addr}", profileHandler)
}

// Render serves the tavern's public pages: home (leaderboard +
// guestbook), board (full leaderboard), u/<addr> (one regular).
func Render(path string) string {
	return router.Render(path)
}

func homeHandler(res *mux.ResponseWriter, req *mux.Request) {
	today := DayNumber(time.Now().Unix())
	regs, total := GetStats()

	var b bytes.Buffer
	b.WriteString("# 🍺 Tavern Regulars\n\n")
	b.WriteString("A daily check-in tavern on Gno.land. Show up every day, grow your streak, earn your title, and sign the guestbook. One check-in per UTC day — miss a day and your streak resets.\n\n")
	b.WriteString(ufmt.Sprintf("**%d regulars** · **%d check-ins** · season (round) **#%d**\n\n", regs, total, SeasonOf(today)))

	b.WriteString("## 🏆 Top regulars\n\n")
	writeBoard(&b, today, 10)
	b.WriteString(ufmt.Sprintf("\n[Full leaderboard](%s:board)\n\n", RealmPath))

	b.WriteString("## 📖 Guestbook — latest check-ins\n\n")
	if len(feed) == 0 {
		b.WriteString("_No one has checked in yet. Be the first regular!_\n\n")
	} else {
		b.WriteString("| Who | Streak | Note |\n|---|---|---|\n")
		n := len(feed)
		if n > 10 {
			n = 10
		}
		for i := 0; i < n; i++ {
			e := feed[i]
			note := e.Msg
			if note == "" {
				note = "—"
			}
			b.WriteString(ufmt.Sprintf("| [%s](%s:u/%s) | %d %s | %s |\n",
				shortAddr(e.Addr), RealmPath, e.Addr.String(), e.Streak, BadgeEmoji(e.Streak), note))
		}
		b.WriteString("\n")
	}

	b.WriteString("## 🎖️ Titles\n\n")
	b.WriteString("| Streak | Title |\n|---|---|\n")
	b.WriteString("| 30+ | 👑 Tavern Legend |\n| 14+ | 🍺 Regular |\n| 7+ | 🪑 Familiar Face |\n| 3+ | 👋 New Face |\n| 1+ | 🍻 First Pint |\n\n")

	b.WriteString("## 🚪 Check in\n\n")
	b.WriteString(ufmt.Sprintf("[Check in from your browser](%s$help&func=CheckIn&msg=Cheers!)\n\n", RealmPath))
	b.WriteString("Or with gnokey:\n\n```\n")
	b.WriteString(ufmt.Sprintf("gnokey maketx call -pkgpath \"gno.land%s\" -func CheckIn -args \"Cheers!\" -gas-fee 1000000ugnot -gas-wanted 2000000 -send \"\" -broadcast -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n", RealmPath))
	b.WriteString("```\n\n")
	b.WriteString("_Days are UTC days. The day flips at 00:00 UTC._\n")

	res.Write(b.String())
}

func boardHandler(res *mux.ResponseWriter, req *mux.Request) {
	today := DayNumber(time.Now().Unix())
	var b bytes.Buffer
	b.WriteString("# 🏆 Tavern Regulars — full leaderboard\n\n")
	writeBoard(&b, today, 0)
	b.WriteString(ufmt.Sprintf("\n[← Back to the tavern](%s)\n", RealmPath))
	res.Write(b.String())
}

func profileHandler(res *mux.ResponseWriter, req *mux.Request) {
	addrStr := req.GetVar("addr")
	addr := address(addrStr)
	reg := getRegular(addr)

	var b bytes.Buffer
	if reg == nil {
		b.WriteString(ufmt.Sprintf("# %s\n\nThis address has never checked in at the tavern.\n\n[← Back to the tavern](%s)\n", shortAddr(addr), RealmPath))
		res.Write(b.String())
		return
	}

	today := DayNumber(time.Now().Unix())
	live := LiveStreak(reg.LastDay, reg.Streak, today)
	b.WriteString(ufmt.Sprintf("# %s %s\n\n", BadgeEmoji(live), shortAddr(addr)))
	b.WriteString(ufmt.Sprintf("- **Title:** %s\n", BadgeFor(live)))
	b.WriteString(ufmt.Sprintf("- **Live streak:** %d days\n", live))
	b.WriteString(ufmt.Sprintf("- **Best streak:** %d days\n", reg.Best))
	b.WriteString(ufmt.Sprintf("- **Total check-ins:** %d\n", reg.Total))
	b.WriteString(ufmt.Sprintf("- **This season (#%d):** %d check-ins\n", reg.SeasonID, reg.SeasonCount))
	b.WriteString(ufmt.Sprintf("- **Checked in today:** %s\n", yesNo(reg.LastDay == today)))
	if reg.LastMsg != "" {
		b.WriteString(ufmt.Sprintf("- **Last guestbook note:** “%s”\n", reg.LastMsg))
	}
	b.WriteString(ufmt.Sprintf("\n[← Back to the tavern](%s)\n", RealmPath))
	res.Write(b.String())
}

// writeBoard renders the leaderboard table. limit <= 0 renders everyone.
func writeBoard(b *bytes.Buffer, today int64, limit int) {
	board := sortedRegulars(today)
	if len(board) == 0 {
		b.WriteString("_The board is empty — no regulars yet._\n")
		return
	}
	b.WriteString("| # | Regular | Streak | Title | Total | Best |\n|---|---|---|---|---|---|\n")
	n := len(board)
	if limit > 0 && n > limit {
		n = limit
	}
	for i := 0; i < n; i++ {
		reg := board[i]
		live := LiveStreak(reg.LastDay, reg.Streak, today)
		b.WriteString(ufmt.Sprintf("| %d | [%s](%s:u/%s) | %d | %s %s | %d | %d |\n",
			i+1, shortAddr(reg.Addr), RealmPath, reg.Addr.String(), live, BadgeEmoji(live), BadgeFor(live), reg.Total, reg.Best))
	}
}

// sortedRegulars returns every regular, best-ranked first.
func sortedRegulars(today int64) []*Regular {
	var out []*Regular
	regulars.Iterate("", "", func(key string, value any) bool {
		out = append(out, value.(*Regular))
		return false
	})
	// Insertion sort: tavern scale, and it keeps Render gas predictable.
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && rankLess(keyOf(out[j], today), keyOf(out[j-1], today)); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func keyOf(reg *Regular, today int64) rankKey {
	return rankKey{
		live:   LiveStreak(reg.LastDay, reg.Streak, today),
		total:  reg.Total,
		joined: reg.JoinedDay,
	}
}

func shortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 13 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func yesNo(v bool) string {
	if v {
		return "yes ✅"
	}
	return "not yet"
}
