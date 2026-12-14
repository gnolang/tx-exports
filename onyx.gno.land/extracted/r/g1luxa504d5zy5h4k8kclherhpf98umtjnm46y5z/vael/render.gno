package vael

import (
	"strings"
	"time"

	"gno.land/p/nt/mux/v0"

	"gno.land/p/g1luxa504d5zy5h4k8kclherhpf98umtjnm46y5z/vael/halls"
)

var router = mux.NewRouter()

func init() {
	router.HandleFunc("", renderHome)
	router.HandleFunc("house/{h}", renderHouse)
	router.HandleFunc("player/{addr}", renderPlayer)
	router.HandleFunc("season/{n}", renderSeason)
}

// Render serves the kingdom's pages on gno.land.
func Render(path string) string { return router.Render(path) }

func renderHome(res *mux.ResponseWriter, req *mux.Request) {
	s := current()
	var b strings.Builder
	b.WriteString("# The Kingdom of Vael\n\n")
	b.WriteString("Eight noble houses compete for the Ashen Throne. Every hall game, every die and every crown below is played and judged on gno.land.\n\n")
	b.WriteString("**Season " + itoa(s.N) + "** · ends " + s.Ends.UTC().Format("Jan 2, 15:04 UTC") + " · pot **" + itoa64(pot) + " Gold** · Library bank " + itoa64(bank) + " Gold\n\n")
	b.WriteString("## The race for the throne\n\n| House | Sigil | Favour | Sworn | Hall |\n|---|---|---:|---:|---|\n")
	order := ranked(s)
	var top int64 = 1
	if s.Favour[order[0]] > 0 {
		top = s.Favour[order[0]]
	}
	for _, h := range order {
		b.WriteString("| [" + houseNames[h] + "](:house/" + itoa(h) + ") | " + houseSigils[h] + " | " + itoa64(s.Favour[h]) + " " + bar(s.Favour[h], top) +
			" | " + itoa(s.Members[h]) + " | " + hallNames[h] + judgedMark(h) + " |\n")
	}
	b.WriteString("\n✓ = judged on chain: the kingdom replays your moves from the round's seed, so only a real win earns favour.\n\n")
	b.WriteString("## Chronicle\n\n")
	if len(chronicle) == 0 {
		b.WriteString("_Nothing has happened yet. Draw Gold from the Mint and swear to a house._\n")
	}
	for i := len(chronicle) - 1; i >= 0; i-- {
		e := chronicle[i]
		b.WriteString("- " + e.At.UTC().Format("Jan 2 15:04") + " · " + e.Text + "\n")
	}
	b.WriteString("\n## Play\n\n")
	b.WriteString("1. [Claim](" + help("Claim") + ") Gold from the Mint (1,000 the first time, then 500 a day)\n")
	b.WriteString("2. [Join](" + help("Join") + ") a house (0 Ashveil … 7 Sorrel)\n")
	b.WriteString("3. [Enter](" + help("Enter") + ") its hall and play in the browser, then [Finish](" + help("Finish") + ") with your moves\n")
	b.WriteString("4. Dice at the [Library](" + help("Stake") + "), seals from the [Wardens](" + help("Seal") + "), and [EndSeason](" + help("EndSeason") + ") when it's due\n\n")
	held, owed := Solvency()
	books := "balanced"
	if held != owed {
		books = "NOT balanced"
	}
	b.WriteString("The books: the kingdom holds " + itoa64(held) + " Gold and owes " + itoa64(owed) + " (pot, bank, open stakes, unclaimed crowns): " + books + ".\n\n")
	b.WriteString("Rounds played: " + itoa(roundsEver) + " · wins proven on chain: " + itoa(winsJudged) + " · Gold in the kingdom: " + itoa64(token.TotalSupply()) + "\n")
	if s.N > 1 {
		b.WriteString("\nPast seasons: ")
		for n := s.N - 1; n >= 1 && n >= s.N-10; n-- {
			b.WriteString("[" + itoa(n) + "](:season/" + itoa(n) + ") ")
		}
		b.WriteString("\n")
	}
	res.Write(b.String())
}

func renderHouse(res *mux.ResponseWriter, req *mux.Request) {
	h, ok := atoiSafe(req.GetVar("h"))
	if !ok || h < 0 || h >= Houses {
		res.Write("# No such house\n\n[Back](:)\n")
		return
	}
	s := current()
	var b strings.Builder
	b.WriteString("# House " + houseNames[h] + "\n\n" + houseSigils[h] + " · hall: " + hallNames[h] + judgedMark(h) + " · entry " + itoa64(entry[h]) + " Gold\n\n")
	b.WriteString("Season " + itoa(s.N) + ": **" + itoa64(s.Favour[h]) + " favour**, " + itoa(s.Members[h]) + " sworn. All time: " + itoa(houseRounds[h]) + " rounds, " + itoa(houseWins[h]) + " wins.\n\n")
	b.WriteString("## Its players this season\n\n| Player | Favour |\n|---|---:|\n")
	n := 0
	s.joined.Iterate("", "", func(key string, v any) bool {
		if v.(int) == h {
			who := address(key)
			b.WriteString("| [" + nameOf(who) + "](:player/" + key + ") | " + itoa64(favourIn(s, who)) + " |\n")
			n++
		}
		return n >= 50
	})
	if n == 0 {
		b.WriteString("| _nobody yet_ | |\n")
	}
	b.WriteString("\n[Back to the kingdom](:)\n")
	res.Write(b.String())
}

func renderPlayer(res *mux.ResponseWriter, req *mux.Request) {
	who := address(req.GetVar("addr"))
	if !who.IsValid() {
		res.Write("# Not an address\n\n[Back](:)\n")
		return
	}
	p := &Player{}
	if v, ok := get(players, who.String()); ok {
		p = v.(*Player)
	}
	s := current()
	var b strings.Builder
	b.WriteString("# " + nameOf(who) + "\n\n`" + who.String() + "`\n\n")
	if h, ok := houseIn(s, who); ok {
		b.WriteString("Sworn to **House " + houseNames[h] + "** this season, " + itoa64(favourIn(s, who)) + " favour.\n\n")
	} else {
		b.WriteString("Serves no house this season.\n\n")
	}
	b.WriteString("Gold: " + itoa64(token.BalanceOf(who)) + " · rounds: " + itoa(p.Plays) + " · wins: " + itoa(p.Wins) + "\n\n## Seals\n\n")
	for i := 0; i < SealCount; i++ {
		mark := "☐"
		if p.Seals&(1<<uint(i)) != 0 {
			mark = "☑"
		}
		b.WriteString(mark + " " + sealNames[i] + "  \n")
	}
	b.WriteString("\n## Halls won\n\n")
	any_ := false
	for h := 0; h <= Library; h++ {
		if p.HallsWon&(uint16(1)<<uint(h)) != 0 {
			b.WriteString("- " + hallNames[h] + "\n")
			any_ = true
		}
	}
	if !any_ {
		b.WriteString("_None yet._\n")
	}
	b.WriteString("\n[Back to the kingdom](:)\n")
	res.Write(b.String())
}

func renderSeason(res *mux.ResponseWriter, req *mux.Request) {
	n, ok := atoiSafe(req.GetVar("n"))
	if !ok || n < 1 || n > season {
		res.Write("# No such season\n\n[Back](:)\n")
		return
	}
	s := seasonOf(n)
	var b strings.Builder
	b.WriteString("# Season " + itoa(n) + "\n\n")
	if !s.Ended {
		b.WriteString("Running until " + s.Ends.UTC().Format(time.RFC1123) + ".\n\n")
	} else if s.Crowned == NoHouse {
		b.WriteString("Ended " + s.EndedAt.UTC().Format(time.RFC1123) + " with nobody crowned.\n\n")
	} else {
		b.WriteString("Ended " + s.EndedAt.UTC().Format(time.RFC1123) + ". **House " + houseNames[s.Crowned] + "** took the Ashen Throne and a pot of " + itoa64(s.Pot) + " Gold (" + itoa64(s.Claimed) + " claimed).\n\n")
	}
	b.WriteString("| House | Favour | Sworn |\n|---|---:|---:|\n")
	for _, h := range ranked(s) {
		b.WriteString("| " + houseNames[h] + " | " + itoa64(s.Favour[h]) + " | " + itoa(s.Members[h]) + " |\n")
	}
	b.WriteString("\n[Back to the kingdom](:)\n")
	res.Write(b.String())
}

// ranked lists the houses by favour, highest first (ties: the lower house).
func ranked(s *Season) [Houses]int {
	var order [Houses]int
	for i := range order {
		order[i] = i
	}
	for i := 1; i < Houses; i++ {
		for j := i; j > 0 && s.Favour[order[j]] > s.Favour[order[j-1]]; j-- {
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	return order
}

func bar(v, top int64) string {
	n := int(v * 12 / top)
	return strings.Repeat("█", n) + strings.Repeat("░", 12-n)
}

func judgedMark(h int) string {
	if h < Library && isJudged(h) {
		return " ✓"
	}
	return ""
}

func help(fn string) string { return "$help&func=" + fn }

func atoiSafe(s string) (int, bool) {
	if s == "" || len(s) > 9 {
		return 0, false
	}
	n := 0
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
		n = n*10 + int(s[i]-'0')
	}
	return n, true
}

func isJudged(h int) bool { return halls.Judged(h) }
