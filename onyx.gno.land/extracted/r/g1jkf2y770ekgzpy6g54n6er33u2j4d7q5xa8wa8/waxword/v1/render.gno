package waxword

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"

	wp "gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/wordplay/v1"
)

// Render serves every page. gnoweb is the whole UI.
//
//	""                       today's puzzle, tavern board, leaderboards
//	"day/<n>"                one day's results (answer once the day is over)
//	"player/<addr>"          stats, today's board (colors only), share grid
//	"player/<addr>/letters"  the same board with letters (spoilers!)
//	"duels"                  all duels, newest first
//	"duel/<id>"              a duel board with the right forms
//	"how"                    rules and how the seals work
//	"api/..."                JSON for the web player (see renderAPI)
func Render(path string) string {
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch parts[0] {
	case "":
		return renderHome()
	case "day":
		if len(parts) > 1 {
			if n, err := strconv.Atoi(parts[1]); err == nil {
				return renderDay(n)
			}
		}
	case "player":
		if len(parts) > 1 && address(parts[1]).IsValid() {
			return renderPlayer(address(parts[1]), len(parts) > 2 && parts[2] == "letters")
		}
	case "duels":
		return renderDuels()
	case "duel":
		if len(parts) > 1 {
			if id, err := strconv.ParseUint(parts[1], 10, 64); err == nil && duels.Has(duelKey(id)) {
				return renderDuel(mustDuel(id))
			}
		}
	case "how":
		return renderHow()
	case "api":
		return renderAPI(parts[1:])
	}
	return "# 🕯️ Waxword\n\nThat page does not exist. [Back to the tavern](" + link("") + ")\n"
}

// ------------------------------------------------------------------ home

func renderHome() string {
	n := Today()
	d := getDay(n)
	var b strings.Builder
	b.WriteString("# 🕯️ Waxword\n\n")
	b.WriteString("*A five-letter word, sealed in wax. One puzzle a day for the whole tavern, and duels where the setter cannot lie.*\n\n")
	b.WriteString(mdLink("How it works", link("how")) + " · " + mdLink("Duels", link("duels")))
	if playerURL != "" {
		b.WriteString(" · " + mdLink("▶ Play in the web player", playerURL))
	}
	b.WriteString("\n\n")

	b.WriteString("## Puzzle #" + itoa(n) + " · " + dayDate(n) + "\n\n")
	if d == nil {
		b.WriteString("🔒 **Still sealed.** Nobody has guessed yet today. Your first guess breaks the seal and draws today's word.\n\n")
	} else {
		b.WriteString("🔓 Seal broken at block " + i64(d.Opened) + " by " + addrLink(d.Opener) + " · **" +
			itoa(len(d.Order)) + "** playing · **" + itoa(len(d.Solvers)) + "** solved · " + itoa(d.Guesses) + " guesses\n\n")
	}
	b.WriteString("<gno-form exec=\"Guess\">\n<gno-input name=\"word\" type=\"text\" placeholder=\"your five-letter guess, e.g. crane\" />\n</gno-form>\n\n")
	b.WriteString("Marks: 🟩 right spot · 🟨 in the word, elsewhere · ⬛ not in the word. Six guesses. ")
	b.WriteString("Then open **your board** at `" + link("player/") + "<your address>` (gnoweb cannot know who you are), ")
	b.WriteString("or use the web player. Hard mode: " + mdLink("on", txlink.NewLink("SetHardMode").AddArgs("on", "true").URL()) +
		" / " + mdLink("off", txlink.NewLink("SetHardMode").AddArgs("on", "false").URL()) + ".\n\n")

	if d != nil && len(d.Order) > 0 {
		b.WriteString("### Today's tavern (no spoilers)\n\n")
		b.WriteString(leaderboard(d, false))
	}

	if y := getDay(n - 1); y != nil {
		b.WriteString("### Yesterday: puzzle #" + itoa(y.Num) + " was **" + strings.ToUpper(y.answer) + "**\n\n")
		b.WriteString(itoa(len(y.Solvers)) + " of " + itoa(len(y.Order)) + " solved. " + mdLink("Full results", link("day/"+itoa(y.Num))) + "\n\n")
	}

	b.WriteString("### 🔥 Streaks\n\n")
	b.WriteString(streakBoard(n))

	b.WriteString("### ⚔️ Open seals\n\n")
	open := 0
	duels.ReverseIterate("", "", func(_ string, v any) bool {
		du := v.(*Duel)
		if du.Outcome == "" && du.Challenger == "" {
			b.WriteString("- " + mdLink("Duel #"+u64(du.ID), link("duel/"+u64(du.ID))) + " by " + addrLink(du.Setter) + clueSuffix(du) + "\n")
			open++
		}
		return open >= 5
	})
	if open == 0 {
		b.WriteString("No open seals right now. Seal a word for a friend: see " + mdLink("Duels", link("duels")) + ".\n")
	}
	b.WriteString("\n---\n\n" + itoa(players.Size()) + " players · " + itoa(allGuesses) + " daily guesses · " + itoa(duels.Size()) + " duels · day rolls over at 00:00 UTC\n")
	return b.String()
}

// leaderboard lists a day's players: solvers by fewest guesses then speed,
// then everyone still playing or out of guesses.
func leaderboard(d *Day, letters bool) string {
	var b strings.Builder
	b.WriteString("| # | Player | Result | Board |\n| --- | --- | --- | --- |\n")
	ranked := rankSolvers(d)
	medals := []string{"🥇", "🥈", "🥉"}
	for i, p := range ranked {
		pos := itoa(i + 1)
		if i < len(medals) {
			pos = medals[i]
		}
		b.WriteString("| " + pos + " | " + addrLink(p.Player) + " | " + itoa(len(p.Guesses)) + "/6" + star(p) + " | " + rowsInline(p, letters) + " |\n")
	}
	for _, a := range d.Order {
		p := d.play(a)
		if p.Solved {
			continue
		}
		status := "⏳ " + itoa(len(p.Guesses)) + "/6"
		if p.Done {
			status = "💀 X/6"
		}
		b.WriteString("| · | " + addrLink(p.Player) + " | " + status + star(p) + " | " + rowsInline(p, letters) + " |\n")
	}
	return b.String() + "\n"
}

func rankSolvers(d *Day) []*Play {
	var out []*Play
	for _, a := range d.Solvers {
		out = append(out, d.play(a))
	}
	// insertion sort: fewer guesses first, then earlier finish (solve order is
	// already by finish height, so a stable sort on guesses is enough)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && len(out[j].Guesses) < len(out[j-1].Guesses); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// rowsInline shows a play in a table cell: a letter-free mini board while
// the day is live, the guessed words once it is over.
func rowsInline(p *Play, letters bool) string {
	if !letters {
		return wp.Image("board", wp.MiniBoard(p.Marks))
	}
	var rows []string
	for _, g := range p.Guesses {
		rows = append(rows, strings.ToUpper(g))
	}
	return wp.Image("board", wp.MiniBoard(p.Marks)) + " `" + strings.Join(rows, " ") + "`"
}

func streakBoard(today int) string {
	type row struct {
		p *Player
		s int
	}
	var rows []row
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Player)
		if s := p.CurrentStreak(today); s > 0 || p.Won > 0 {
			rows = append(rows, row{p, s})
		}
		return false
	})
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && (rows[j].s > rows[j-1].s || (rows[j].s == rows[j-1].s && rows[j].p.Won > rows[j-1].p.Won)); j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) == 0 {
		return "No streaks yet. Solve today's puzzle to start one.\n\n"
	}
	var b strings.Builder
	b.WriteString("| Player | Streak | Best | Won | Win % |\n| --- | --- | --- | --- | --- |\n")
	for i, r := range rows {
		if i == 10 {
			break
		}
		b.WriteString("| " + addrLink(r.p.Addr) + " | 🔥 " + itoa(r.s) + " | " + itoa(r.p.BestStreak) + " | " + itoa(r.p.Won) + "/" + itoa(r.p.Played) + " | " + pct(r.p.Won, r.p.Played) + " |\n")
	}
	return b.String() + "\n"
}

// ------------------------------------------------------------------- day

func renderDay(n int) string {
	d := getDay(n)
	var b strings.Builder
	b.WriteString("# Puzzle #" + itoa(n) + " · " + dayDate(n) + "\n\n" + mdLink("← Tavern", link("")) + "\n\n")
	if d == nil {
		b.WriteString("Nobody broke this seal.\n")
		return b.String()
	}
	over := n < Today()
	if over {
		b.WriteString("The word was **" + strings.ToUpper(d.answer) + "**.\n\n")
	} else {
		b.WriteString("🔓 In play now. The word is revealed here after 00:00 UTC.\n\n")
	}
	b.WriteString("Opened at block " + i64(d.Opened) + " by " + addrLink(d.Opener) + " · " + itoa(len(d.Order)) + " players · " + itoa(d.Guesses) + " guesses\n\n")
	b.WriteString(leaderboard(d, over))
	return b.String()
}

// ---------------------------------------------------------------- player

func renderPlayer(a address, letters bool) string {
	n := Today()
	p := getPlayerOrNil(a)
	var b strings.Builder
	b.WriteString("# 🕯️ " + shortAddr(a) + "\n\n" + mdLink("← Tavern", link("")) + "\n\n")
	if p == nil {
		b.WriteString("This address has not played yet.\n")
		return b.String()
	}
	if d := getDay(n); d != nil {
		if pl := d.play(a); pl != nil {
			b.WriteString("## Puzzle #" + itoa(n) + star(pl) + "\n\n")
			hide := !letters
			b.WriteString(wp.Image("board", wp.Board("Waxword #"+itoa(n), pl.Guesses, pl.Marks, hide)) + "\n\n")
			if letters {
				b.WriteString(wp.Image("keyboard", wp.KeyboardSVG(wp.Keyboard(pl.Guesses, pl.Marks))) + "\n\n")
				b.WriteString(mdLink("Hide letters", link("player/"+a.String())) + "\n\n")
			} else {
				b.WriteString("Letters hidden so nobody gets spoiled. " + mdLink("Show letters and keyboard (spoilers!)", link("player/"+a.String()+"/letters")) + "\n\n")
			}
			switch {
			case pl.Solved:
				b.WriteString("✅ Solved in " + itoa(len(pl.Guesses)) + ". Share it:\n\n")
			case pl.Done:
				b.WriteString("💀 Out of guesses. The word is revealed tomorrow. Share it:\n\n")
			default:
				b.WriteString("⏳ " + itoa(wp.MaxGuesses-len(pl.Guesses)) + " guesses left.\n\n<gno-form exec=\"Guess\">\n<gno-input name=\"word\" type=\"text\" placeholder=\"next guess\" />\n</gno-form>\n\n")
			}
			if pl.Done {
				b.WriteString("```\n" + wp.ShareText("Waxword #"+itoa(n), pl.Marks, pl.Hard) + "\n```\n\n")
			}
		}
	}
	b.WriteString("## Stats\n\n")
	b.WriteString("| Played | Win % | Streak | Best | Hard mode |\n| --- | --- | --- | --- | --- |\n")
	b.WriteString("| " + itoa(p.Played) + " | " + pct(p.Won, p.Played) + " | 🔥 " + itoa(p.CurrentStreak(n)) + " | " + itoa(p.BestStreak) + " | " + onOff(p.Hard) + " |\n\n")
	b.WriteString(wp.Image("guess distribution", wp.Histogram(p.Dist, p.Fails, todayResult(a, n))) + "\n\n")
	if p.DuelsSet+p.DuelsPlayed > 0 {
		b.WriteString("**Duels:** " + itoa(p.DuelWins) + " won · " + itoa(p.DuelLosses) + " lost · " + itoa(p.DuelsSet) + " sealed")
		if p.Lies > 0 {
			b.WriteString(" · 🤥 caught lying " + itoa(p.Lies) + "x")
		}
		if p.Forfeits > 0 {
			b.WriteString(" · 💤 forfeited " + itoa(p.Forfeits) + "x")
		}
		b.WriteString("\n\n")
	}
	if len(p.Days) > 0 {
		b.WriteString("**History:** ")
		for i := len(p.Days) - 1; i >= 0 && i >= len(p.Days)-14; i-- {
			b.WriteString(mdLink("#"+itoa(p.Days[i]), link("day/"+itoa(p.Days[i]))) + " ")
		}
		b.WriteString("\n")
	}
	return b.String()
}

func todayResult(a address, n int) int {
	if d := getDay(n); d != nil {
		if p := d.play(a); p != nil && p.Solved {
			return len(p.Guesses)
		}
	}
	return 0
}

func getPlayerOrNil(a address) *Player {
	if v := players.Get(a.String()); v != nil {
		return v.(*Player)
	}
	return nil
}

// ----------------------------------------------------------------- duels

func renderDuels() string {
	var b strings.Builder
	b.WriteString("# ⚔️ Duels\n\n" + mdLink("← Tavern", link("")) + "\n\n")
	b.WriteString("Seal a word for a friend. Your word stays off-chain as a salted sha256 until you unseal it, and every mark you give is checked then: **one false mark and you lose as a liar.**\n\n")
	b.WriteString("1. Pick a word and a long random salt (12-64 chars of a-z A-Z 0-9 - _). Keep both.\n")
	b.WriteString("2. Compute the seal off-chain: `printf 'waxword:v1:%s:%s' WORD SALT | sha256sum` (or use the web player).\n")
	b.WriteString("3. Seal it below. Leave challenger empty to let anyone take it.\n\n")
	b.WriteString("<gno-form exec=\"Seal\">\n<gno-input name=\"commitment\" type=\"text\" placeholder=\"64-hex sha256 seal\" />\n" +
		"<gno-input name=\"challenger\" type=\"text\" placeholder=\"challenger address (optional)\" />\n" +
		"<gno-input name=\"clue\" type=\"text\" placeholder=\"clue (optional, 60 chars)\" />\n</gno-form>\n\n")
	if duels.Size() == 0 {
		b.WriteString("No duels yet.\n")
		return b.String()
	}
	b.WriteString("| Duel | Setter | Challenger | Rounds | Status |\n| --- | --- | --- | --- | --- |\n")
	duels.ReverseIterate("", "", func(_ string, v any) bool {
		d := v.(*Duel)
		ch := "open"
		if d.Challenger != "" {
			ch = addrLink(d.Challenger)
		}
		b.WriteString("| " + mdLink("#"+u64(d.ID), link("duel/"+u64(d.ID))) + " | " + addrLink(d.Setter) + " | " + ch + " | " + itoa(len(d.Guesses)) + "/6 | " + duelStatus(d) + " |\n")
		return false
	})
	return b.String()
}

func renderDuel(d *Duel) string {
	id := u64(d.ID)
	var b strings.Builder
	b.WriteString("# ⚔️ Duel #" + id + "\n\n" + mdLink("← Duels", link("duels")) + "\n\n")
	ch := "*anyone: the first guess takes it*"
	if d.Challenger != "" {
		ch = addrLink(d.Challenger)
	}
	b.WriteString("**Setter:** " + addrLink(d.Setter) + " · **Challenger:** " + ch + "\n\n")
	if d.Clue != "" {
		b.WriteString("**Clue:** " + d.Clue + "\n\n")
	}
	b.WriteString("**Seal:** `" + d.Commitment + "`\n\n")
	b.WriteString("**Status:** " + duelStatus(d) + "\n\n")
	title := "Duel #" + id
	if d.Word != "" {
		title += " · " + strings.ToUpper(d.Word)
	}
	b.WriteString(wp.Image("duel board", wp.Board(title, d.Guesses, d.Marks, false)))
	if d.Outcome == OutLiar {
		if w, err := wp.Normalize(d.Word); err == nil {
			truth := make([]string, len(d.Guesses))
			for i, g := range d.Guesses {
				truth[i] = wp.Score(g, w)
			}
			b.WriteString(" " + wp.Image("the truth", wp.Board("The truth", d.Guesses, truth, false)))
		}
	}
	b.WriteString("\n\n")

	if d.Outcome != "" {
		b.WriteString(outcomeText(d) + "\n\n")
		if d.Word != "" {
			b.WriteString("Anyone can check the seal: `printf 'waxword:v1:%s:%s' " + d.Word + " <salt> | sha256sum` gives `" + d.Commitment[:12] + "…` (the salt is in the Unseal transaction).\n\n")
		}
		return b.String()
	}
	switch {
	case d.Pending():
		b.WriteString("### Setter: mark guess " + itoa(len(d.Guesses)) + " (" + strings.ToUpper(d.Guesses[len(d.Guesses)-1]) + ")\n\n")
		b.WriteString("Five symbols: `g` right spot, `y` elsewhere, `x` absent. Lie and you lose at unseal.\n\n")
		b.WriteString("<gno-form exec=\"Mark\">\n<gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n<gno-input name=\"marks\" type=\"text\" placeholder=\"e.g. xgyxx\" />\n</gno-form>\n\n")
	case d.Over():
		b.WriteString("### Setter: unseal to settle\n\n")
	default:
		b.WriteString("### Challenger: strike\n\n<gno-form exec=\"Strike\">\n<gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n<gno-input name=\"word\" type=\"text\" placeholder=\"your guess\" />\n</gno-form>\n\n")
	}
	b.WriteString("<gno-form exec=\"Unseal\">\n<gno-input name=\"id\" type=\"number\" value=\"" + id + "\" readonly=\"true\" />\n<gno-input name=\"word\" type=\"text\" placeholder=\"sealed word (setter)\" />\n<gno-input name=\"salt\" type=\"text\" placeholder=\"salt (setter)\" />\n</gno-form>\n\n")
	if d.Challenger != "" && (d.Pending() || d.Over()) {
		b.WriteString("Setter silent for 24h? The challenger can " + mdLink("claim the win", txlink.NewLink("Claim").AddArgs("id", id).URL()) + ".\n")
	}
	return b.String()
}

func duelStatus(d *Duel) string {
	switch {
	case d.Outcome != "":
		return "settled: " + d.Outcome
	case d.Challenger == "":
		return "🟢 open seal"
	case d.Pending():
		return "⏳ setter to mark"
	case d.Over():
		return "🔏 setter to unseal"
	}
	return "🎯 challenger to strike"
}

func outcomeText(d *Duel) string {
	switch d.Outcome {
	case OutSolved:
		return "🏆 **" + shortAddr(d.Challenger) + " cracked the seal in " + itoa(len(d.Guesses)) + ".** Every mark checked out honest."
	case OutStumped:
		return "🛡️ **The setter held the seal.** Six honest marks, no solve."
	case OutLiar:
		if d.LieRound == 0 {
			return "🤥 **Liar!** The sealed word is not in the dictionary. Challenger wins."
		}
		return "🤥 **Liar!** The mark given in round " + itoa(d.LieRound) + " does not match the sealed word. Challenger wins."
	case OutForfeit:
		return "💤 **Forfeit.** The setter went silent for 24h. Challenger wins."
	case OutConceded:
		return "🏳️ **Conceded.** The setter unsealed early. Challenger wins."
	case OutAbandoned:
		return "💤 **Abandoned.** The challenger went silent for 24h. Setter wins."
	case OutCancelled:
		return "Cancelled before anyone guessed."
	}
	return ""
}

func clueSuffix(d *Duel) string {
	if d.Clue == "" {
		return ""
	}
	return ": *" + d.Clue + "*"
}

// ------------------------------------------------------------------- how

func renderHow() string {
	return "# How Waxword works\n\n" + mdLink("← Tavern", link("")) + "\n\n" +
		"## The daily puzzle\n\n" +
		"- Everyone gets the same five-letter word each UTC day, six guesses, the usual marks. Duplicate letters follow the standard rule: extra copies turn grey.\n" +
		"- **Nobody posts the puzzle.** The first guess of the day breaks the seal: the realm hashes the previous seed, the day number, the block height, the opener's address and a digest of all of yesterday's guesses, and picks an answer from " + itoa(answerPoolSize()) + " common words. Not even the deployer can know a day's word in advance, and it never repeats while unused words remain.\n" +
		"- Streaks count consecutive solved days. Hard mode (greens stay, yellows reused) earns a ⭐.\n" +
		"- **What is public:** a blockchain has no secrets. Once a day is open, its word sits in realm state, and every guess is a public transaction. Waxword never prints today's word or other players' letters, but a determined cheater can dig it out, just like the answer list shipped inside the original web game. The daily mode is for fun and streaks; for a trustless game, duel.\n\n" +
		"## Duels: commit-reveal\n\n" +
		"1. The setter commits `sha256(\"waxword:v1:\" + word + \":\" + salt)`. Only the hash goes on-chain. The salt (12+ chars) stops anyone from hashing all ~6,500 words to find it.\n" +
		"2. The challenger strikes a guess; the setter answers with marks. Repeat up to six times.\n" +
		"3. The setter unseals with the word and salt. The realm checks the hash, scores any guess still waiting and **replays every mark**. One false mark, or a sealed word outside the dictionary, and the setter loses as a liar, branded on their profile.\n" +
		"4. A setter who goes silent for 24h on their move forfeits; a challenger who goes silent lets the setter unseal for the win.\n\n" +
		"## Calls\n\n" +
		"| Function | Who | What |\n| --- | --- | --- |\n" +
		"| `Guess(word)` | anyone | daily guess, returns marks |\n" +
		"| `SetHardMode(on)` | anyone | hard mode for your next puzzle |\n" +
		"| `Seal(commitment, challenger, clue)` | setter | open a duel |\n" +
		"| `Strike(id, word)` | challenger | guess in a duel |\n" +
		"| `Mark(id, marks)` | setter | answer a guess with g/y/x |\n" +
		"| `Unseal(id, word, salt)` | setter | reveal and settle |\n" +
		"| `Claim(id)` | challenger | win against a silent setter |\n" +
		"| `Answer(day)` | read | a past day's word |\n\n" +
		"The scoring, dictionaries, commitments and SVG boards are a reusable package: `" + wpPkg + "`.\n"
}

const wpPkg = "gno.land/p/g1jkf2y770ekgzpy6g54n6er33u2j4d7q5xa8wa8/wordplay/v1"

// ------------------------------------------------------------------- api

// renderAPI returns JSON for the web player:
//
//	api/status              today's number, seal state and counts
//	api/play/<addr>         today's play of an address
//	api/duel/<id>           a duel
func renderAPI(parts []string) string {
	if len(parts) == 0 {
		return `{"error":"unknown endpoint"}`
	}
	n := Today()
	switch parts[0] {
	case "status":
		d := getDay(n)
		np, solved, opened := 0, 0, d != nil
		if opened {
			np, solved = len(d.Order), len(d.Solvers)
		}
		return `{"today":` + itoa(n) + `,"date":"` + dayDate(n) + `","opened":` + strconv.FormatBool(opened) +
			`,"players":` + itoa(np) + `,"solved":` + itoa(solved) + `,"duels":` + itoa(duels.Size()) + `}`
	case "play":
		if len(parts) < 2 || !address(parts[1]).IsValid() {
			break
		}
		a := address(parts[1])
		var p *Play
		if d := getDay(n); d != nil {
			p = d.play(a)
		}
		hard := false
		streak := 0
		if pl := getPlayerOrNil(a); pl != nil {
			hard, streak = pl.Hard, pl.CurrentStreak(n)
		}
		if p == nil {
			return `{"day":` + itoa(n) + `,"guesses":[],"marks":[],"solved":false,"done":false,"hard":` + strconv.FormatBool(hard) + `,"streak":` + itoa(streak) + `}`
		}
		return `{"day":` + itoa(n) + `,"guesses":` + jsonList(p.Guesses) + `,"marks":` + jsonList(p.Marks) +
			`,"solved":` + strconv.FormatBool(p.Solved) + `,"done":` + strconv.FormatBool(p.Done) +
			`,"hard":` + strconv.FormatBool(p.Hard) + `,"streak":` + itoa(streak) + `}`
	case "duel":
		if len(parts) < 2 {
			break
		}
		id, err := strconv.ParseUint(parts[1], 10, 64)
		if err != nil || !duels.Has(duelKey(id)) {
			break
		}
		d := mustDuel(id)
		return `{"id":` + u64(d.ID) + `,"setter":"` + d.Setter.String() + `","challenger":"` + d.Challenger.String() +
			`","commitment":"` + d.Commitment + `","clue":"` + d.Clue + `","guesses":` + jsonList(d.Guesses) +
			`,"marks":` + jsonList(d.Marks) + `,"word":"` + d.Word + `","outcome":"` + d.Outcome + `","status":"` + duelStatus(d) + `"}`
	}
	return `{"error":"unknown endpoint"}`
}

// jsonList encodes strings that are known to be JSON-safe (a-z, g/y/x).
func jsonList(xs []string) string {
	if len(xs) == 0 {
		return "[]"
	}
	return `["` + strings.Join(xs, `","`) + `"]`
}

// --------------------------------------------------------------- helpers

func answerPoolSize() int { return fivewordsAnswersLen() }

func star(p *Play) string {
	if p.Hard {
		return " ⭐"
	}
	return ""
}

func dayDate(n int) string {
	return time.Unix((launchDay+int64(n-1))*SecondsPerDay, 0).UTC().Format("Mon 2 Jan 2006")
}

func pct(a, b int) string {
	if b == 0 {
		return "0%"
	}
	return itoa(a*100/b) + "%"
}

func onOff(b bool) string {
	if b {
		return "on ⭐"
	}
	return "off"
}

func addrLink(a address) string {
	return "[" + shortAddr(a) + "](" + link("player/"+a.String()) + ")"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 13 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func mdLink(label, href string) string { return "[" + label + "](" + href + ")" }

func link(page string) string {
	p := "/" + strings.TrimPrefix(unsafe.CurrentRealm().PkgPath(), "gno.land/")
	if page == "" {
		return p
	}
	return p + ":" + page
}

func i64(n int64) string { return strconv.FormatInt(n, 10) }
