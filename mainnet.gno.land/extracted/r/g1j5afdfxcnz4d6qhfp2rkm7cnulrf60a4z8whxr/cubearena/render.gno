package cubearena

import (
	"encoding/base64"
	"net/url"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1j5afdfxcnz4d6qhfp2rkm7cnulrf60a4z8whxr/cube"
	"gno.land/p/nt/ufmt/v0"
)

func img(state, alt string) string {
	return "![" + alt + "](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(cube.SVG(state, 22))) + ")"
}

func gnot(ug int64) string {
	whole := ug / 1_000_000
	frac := ug % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	return strconv.FormatInt(whole, 10) + "." + strings.TrimRight(f, "0") + " GNOT"
}

func short(a address) string {
	s := a.String()
	if len(s) < 12 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func left(d time.Duration) string {
	if d <= 0 {
		return "0m"
	}
	h := int(d.Hours())
	m := int(d.Minutes()) % 60
	if h > 0 {
		return ufmt.Sprintf("%dh %dm", h, m)
	}
	return ufmt.Sprintf("%dm", m)
}

func action(label, fn string, args ...string) string {
	link := realmPath + "$help&func=" + fn
	for i := 0; i+1 < len(args); i += 2 {
		link += "&" + args[i] + "=" + url.QueryEscape(args[i+1])
	}
	return "[" + label + "](" + link + ")"
}

// Render routes: "" home, "round/<id>[?moves=...]", "player/<addr>", "rules".
func Render(path string) string {
	raw := path
	query := ""
	if i := strings.Index(path, "?"); i >= 0 {
		raw, query = path[:i], path[i+1:]
	}
	parts := strings.Split(strings.Trim(raw, "/"), "/")
	switch {
	case len(parts) == 2 && parts[0] == "round":
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# 404\nbad round id"
		}
		q, _ := url.ParseQuery(query)
		return renderRound(id, q.Get("moves"))
	case len(parts) == 2 && parts[0] == "player":
		return renderPlayer(parts[1])
	case parts[0] == "rules":
		return renderRules()
	}
	return renderHome()
}

func renderHome() string {
	var sb strings.Builder
	now := time.Now()
	sb.WriteString("# 🧊 Cube Arena\n\n")
	sb.WriteString("An on-chain Rubik's cube tournament. The realm scrambles the cube, you commit a secret solution, then reveal it. ")
	sb.WriteString("The realm replays every move itself, and the **shortest valid solution wins the pot**. No oracle, no server, no admin.\n\n")
	sb.WriteString(action("➕ Open a round", "OpenRound", "title", "Daily cube", "commitMinutes", "1200", "revealMinutes", "240", "entryFee", "0") + " · [Rules](" + realmPath + ":rules)\n\n")

	sb.WriteString("## Rounds\n\n")
	if rounds.Size() == 0 {
		sb.WriteString("_No rounds yet. Open the first one._\n\n")
	} else {
		sb.WriteString("| # | Title | Phase | Pot | Entries | Best |\n|---|---|---|---|---|---|\n")
		n := 0
		rounds.ReverseIterate("", "", func(_ string, v any) bool {
			r := v.(*Round)
			best := "—"
			if b := r.best(); b != nil {
				best = strconv.Itoa(b.MoveCount) + " moves"
			}
			ph := r.phase(now).String()
			if r.phase(now) == PhaseDone && !r.Finalized {
				ph = "awaiting finalize"
			}
			sb.WriteString(ufmt.Sprintf("| [%d](%s:round/%d) | %s | %s | %s | %d | %s |\n", r.ID, realmPath, r.ID, r.Title, ph, gnot(r.Pot), len(r.order), best))
			n++
			return n >= 20
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## Leaderboard\n\n")
	list := []*Player{}
	players.Iterate("", "", func(_ string, v any) bool {
		list = append(list, v.(*Player))
		return false
	})
	if len(list) == 0 {
		sb.WriteString("_Nobody has played yet._\n")
		return sb.String()
	}
	// insertion sort: wins desc, then best (fewest moves) asc
	for i := 1; i < len(list); i++ {
		for j := i; j > 0 && better(list[j], list[j-1]); j-- {
			list[j], list[j-1] = list[j-1], list[j]
		}
	}
	sb.WriteString("| Player | Wins | Solves | Best | Earned |\n|---|---|---|---|---|\n")
	for i, p := range list {
		if i >= 20 {
			break
		}
		best := "—"
		if p.Best > 0 {
			best = strconv.Itoa(p.Best)
		}
		sb.WriteString(ufmt.Sprintf("| [%s](%s:player/%s) | %d | %d | %s | %s |\n", short(p.Addr), realmPath, p.Addr.String(), p.Wins, p.Solved, best, gnot(p.EarnedUg)))
	}
	return sb.String()
}

func renderRound(id int, moves string) string {
	v := rounds.Get(key(id))
	ok := v != nil
	if !ok {
		return "# 404\nround not found"
	}
	r := v.(*Round)
	now := time.Now()
	ph := r.phase(now)
	var sb strings.Builder
	sb.WriteString(ufmt.Sprintf("# Round %d: %s\n\n", r.ID, r.Title))
	sb.WriteString(ufmt.Sprintf("**Pot:** %s · **Entry fee:** %s · **Entries:** %d · **Phase:** %s\n\n", gnot(r.Pot), gnot(r.EntryFee), len(r.order), ph.String()))
	switch ph {
	case PhaseCommit:
		sb.WriteString("⏳ Commit window closes in **" + left(r.CommitEnd.Sub(now)) + "**, then reveals run for " + left(r.RevealEnd.Sub(r.CommitEnd)) + ".\n\n")
	case PhaseReveal:
		sb.WriteString("🔓 Reveal window closes in **" + left(r.RevealEnd.Sub(now)) + "**.\n\n")
	}

	state := r.State
	title := "Scramble"
	if moves != "" {
		parsed, perr := cube.Parse(moves)
		if perr != "" {
			sb.WriteString("> ⚠️ " + perr + "\n\n")
		} else {
			state = cube.Apply(r.State, parsed)
			title = ufmt.Sprintf("After %d moves", len(parsed))
			if cube.IsSolved(state) {
				title += ": SOLVED ✅"
			}
		}
	}
	sb.WriteString("## " + title + "\n\n")
	sb.WriteString(img(state, "cube") + "\n\n")
	sb.WriteString("**Scramble:** `" + r.Scramble + "`\n\n")
	sb.WriteString("**Facelets (Kociemba URFDLB):** `" + r.State + "`\n\n")
	sb.WriteString("**Seed:** `" + r.Seed + "`\n\n")
	sb.WriteString(ufmt.Sprintf("🧪 Try moves for free, no transaction: add `?moves=R U R'` to this page's URL, e.g. [preview](%s:round/%d?moves=%s).\n\n", realmPath, r.ID, url.QueryEscape("R U R' U'")))

	sb.WriteString("## Play\n\n")
	sb.WriteString("1. Find a solution and pick a secret salt (8+ chars).\n")
	sb.WriteString(ufmt.Sprintf("2. Commit `sha256(\"%d|<moves>|<salt>|<your g1 address>\")` in hex: ", r.ID) + action("Commit", "Commit", "roundID", strconv.Itoa(r.ID)))
	if r.EntryFee > 0 {
		sb.WriteString(" (attach " + strconv.FormatInt(r.EntryFee, 10) + "ugnot)")
	}
	sb.WriteString("\n3. After the commit window: " + action("Reveal", "Reveal", "roundID", strconv.Itoa(r.ID)) + "\n")
	sb.WriteString("4. After the reveal window, anyone can " + action("Finalize", "Finalize", "roundID", strconv.Itoa(r.ID)) + " to pay the winner.\n\n")
	sb.WriteString("Add to the prize: " + action("Sponsor", "Sponsor", "roundID", strconv.Itoa(r.ID)) + "\n\n")

	sb.WriteString("## Entries\n\n")
	if len(r.order) == 0 {
		sb.WriteString("_No entries yet._\n")
		return sb.String()
	}
	sb.WriteString("| # | Player | Status | Moves |\n|---|---|---|---|\n")
	for i, a := range r.order {
		ev := r.entries.Get(a.String())
		e := ev.(*Entry)
		status, mv := "🔒 committed", "—"
		if e.Revealed {
			status, mv = "✅ solved", strconv.Itoa(e.MoveCount)
		}
		if r.Finalized && r.Winner == a {
			status = "🏆 winner"
		}
		sb.WriteString(ufmt.Sprintf("| %d | [%s](%s:player/%s) | %s | %s |\n", i+1, short(a), realmPath, a.String(), status, mv))
	}
	if r.Finalized {
		if r.Winner == "" {
			sb.WriteString("\nNo valid solve; the pot went back to the creator.\n")
		} else {
			ev := r.entries.Get(r.Winner.String())
			sb.WriteString(ufmt.Sprintf("\n🏆 Winning solution (%d moves): `%s`\n", r.WinnerMoves, ev.(*Entry).Moves))
		}
	}
	return sb.String()
}

func renderPlayer(addr string) string {
	v := players.Get(addr)
	ok := v != nil
	if !ok {
		return "# Player\n\nNo games yet for `" + addr + "`."
	}
	p := v.(*Player)
	best := "—"
	if p.Best > 0 {
		best = strconv.Itoa(p.Best) + " moves"
	}
	return ufmt.Sprintf("# Player %s\n\n- Rounds entered: %d\n- Valid solves: %d\n- Wins: %d\n- Best solution: %s\n- Earned: %s\n\n[← Arena](%s)\n",
		short(p.Addr), p.Played, p.Solved, p.Wins, best, gnot(p.EarnedUg), realmPath)
}

func renderRules() string {
	return `# Rules

- **Scramble:** 25 random moves derived from sha256(chain id, height, block time, creator, round id, entropy pool). The entropy pool mixes in every salt revealed in earlier rounds, which nobody knew in advance.
- **Notation:** U R F D L B, with ' (counter-clockwise) or 2 (half turn). Each token is one move (half-turn metric). Max 200 moves.
- **Commit:** hex(sha256("<round>|<moves>|<salt>|<your address>")). Your address is inside the hash, so copying someone's commitment is useless. You may re-commit during the window.
- **Reveal:** the realm checks the hash, then replays your moves on its own cube model. Only a real solve counts.
- **Winner:** fewest moves; a tie goes to the earlier commit. The winner gets the whole pot (sponsorship + entry fees). No solves: the pot returns to the round creator.
- **Bots welcome:** ScrambleState(id) returns the Kociemba facelet string for any solver, Preview(id, moves) checks a candidate without a transaction.

[← Arena](` + realmPath + `)
`
}

func better(a, b *Player) bool {
	if a.Wins != b.Wins {
		return a.Wins > b.Wins
	}
	ba, bb := a.Best, b.Best
	if ba == 0 {
		ba = 1 << 30
	}
	if bb == 0 {
		bb = 1 << 30
	}
	return ba < bb
}
