package sheshbesh

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	bg "gno.land/p/g164ykm7sfnt0zllz837n78tz82r54xeumxdn449/backgammon"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/ufmt/v0"
)

// realmURL is this realm's path on gnoweb.
const realmURL = "/r/g164ykm7sfnt0zllz837n78tz82r54xeumxdn449/sheshbesh"

// helperURL is the static page that keeps a duel player's hash chain. The
// namespace owner can move it with SetHelperURL.
var helperURL = "https://emilhuseyn.github.io/sheshbesh/"

// admin is the account that deployed the realm: the signer of the addpkg
// transaction.
var admin = unsafe.OriginCaller()

// SetHelperURL points the duel links at another copy of the helper page.
// Only the account that deployed the realm may call it.
func SetHelperURL(cur realm, url string) {
	if cur.Previous().Address() != admin {
		panic("only the deployer can set the helper URL")
	}
	if !strings.HasPrefix(url, "https://") || len(url) > 200 || strings.ContainsAny(url, " ()[]<>\"\n") {
		panic("helper URL must be a plain https:// URL")
	}
	helperURL = url
}

// helper links to the duel helper page; args is its fragment ("join=3",
// "move=3&tip=..."). The realm path rides along, so one copy of the page
// serves any deployment.
func helper(args string) string {
	if args != "" {
		args += "&"
	}
	return helperURL + "#" + args + "realm=" + realmURL
}

const coachPicks = 6

// Render serves the club: "" (lobby), "game/N", "game/N/plays", "rules",
// "player/ADDR".
func Render(path string) string {
	route, query, _ := strings.Cut(path, "?")
	parts := strings.Split(strings.Trim(route, "/"), "/")
	switch {
	case route == "":
		return renderHome()
	case parts[0] == "rules":
		return renderRules()
	case parts[0] == "game" && len(parts) >= 2:
		id, err := strconv.Atoi(parts[1])
		g := getGame(id)
		if err != nil || g == nil {
			return "# No such game\n\n[Back to the tavern](" + realmURL + ")\n"
		}
		if len(parts) == 3 && parts[2] == "plays" {
			return renderAllPlays(g, queryValue(query, "reveal"))
		}
		return renderGame(g, queryValue(query, "reveal"))
	case parts[0] == "player" && len(parts) == 2:
		return renderPlayer(parts[1])
	}
	return "# Not found\n\n[Back to the tavern](" + realmURL + ")\n"
}

func queryValue(query, key string) string {
	for _, kv := range strings.Split(query, "&") {
		k, v, _ := strings.Cut(kv, "=")
		if k == key {
			return v
		}
	}
	return ""
}

func gameURL(id int) string { return realmURL + ":game/" + strconv.Itoa(id) }

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:7] + "…" + s[len(s)-4:]
}

func playerLink(a address) string {
	if a == "" {
		return "the house"
	}
	return "[" + short(a) + "](" + realmURL + ":player/" + a.String() + ")"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Sheshbesh\n\n")
	b.WriteString("*Backgammon at the tavern, on gno.land.* In the courtyards and teahouses of Baku the game is **nərd**, also called **şeş-beş**: \"six-five\", after its most famous roll. ")
	b.WriteString("Here the board, the rules and the dice all live in this realm.\n\n")
	b.WriteString("- **Practice:** play the house bot, one click per turn: [**Start a practice game**](" + txlink.NewLink("NewPractice").URL() + ")\n")
	b.WriteString("- **Rated duel:** play another player with dice nobody can rig. Open or join one with the [duel helper](" + helper("") + ").\n")
	b.WriteString("- [Rules, notation and how the dice work](" + realmURL + ":rules)\n\n")

	b.WriteString("## Open duels\n\n")
	n := 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		g := v.(*Game)
		if g.Kind == Duel && g.Status == Open {
			b.WriteString(ufmt.Sprintf("- [Game %d](%s): %s (%d) waits for an opponent, %d h per move. [Join with the helper](%s)\n",
				g.ID, gameURL(g.ID), playerLink(g.White), rating(g.White), int(g.MoveLimit/time.Hour), helper("join="+strconv.Itoa(g.ID))))
			n++
		}
		return n >= 10
	})
	if n == 0 {
		b.WriteString("No open duels. [Open one](" + helper("") + ").\n")
	}

	b.WriteString("\n## Tables in play\n\n")
	b.WriteString("| Game | White | Black | Turn | Pips (W / B) |\n|---|---|---|---|---|\n")
	n = 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		g := v.(*Game)
		if g.Status == Playing {
			b.WriteString(ufmt.Sprintf("| [%d](%s) | %s | %s | %d, %s | %d / %d |\n",
				g.ID, gameURL(g.ID), playerLink(g.White), playerLink(g.Black), len(g.Turns)+1, g.ToMove.String(), g.Pos.Pips(bg.White), g.Pos.Pips(bg.Black)))
			n++
		}
		return n >= 15
	})

	b.WriteString("\n## Finished\n\n")
	n = 0
	games.ReverseIterate("", "", func(_ string, v any) bool {
		g := v.(*Game)
		if g.Status == Finished {
			b.WriteString("- " + resultLine(g) + "\n")
			n++
		}
		return n >= 10
	})
	if n == 0 {
		b.WriteString("None yet.\n")
	}

	b.WriteString("\n## Ladder\n\nRated duels only, Elo with K = 32, everyone starts at 1500.\n\n")
	b.WriteString(renderLadder(10))
	b.WriteString(ufmt.Sprintf("\n## The house\n\nPractice games finished: humans **%d**, house **%d**.\n", houseLoses, houseWins))
	return b.String()
}

func rating(a address) int {
	if p := getPlayer(a); p != nil {
		return p.Rating
	}
	return startRating
}

func renderLadder(limit int) string {
	var rows []*Player
	players.Iterate("", "", func(_ string, v any) bool {
		p := v.(*Player)
		if p.Wins+p.Losses > 0 {
			rows = append(rows, p)
		}
		return false
	})
	// insertion sort by rating, high first
	for i := 1; i < len(rows); i++ {
		for j := i; j > 0 && rows[j].Rating > rows[j-1].Rating; j-- {
			rows[j], rows[j-1] = rows[j-1], rows[j]
		}
	}
	if len(rows) == 0 {
		return "No rated games yet.\n"
	}
	var b strings.Builder
	b.WriteString("| # | Player | Rating | Won | Lost |\n|---|---|---|---|---|\n")
	for i, p := range rows {
		if i == limit {
			break
		}
		b.WriteString(ufmt.Sprintf("| %d | %s | %d | %d | %d |\n", i+1, playerLink(p.Addr), p.Rating, p.Wins, p.Losses))
	}
	return b.String()
}

func resultLine(g *Game) string {
	kind := "practice"
	if g.Kind == Duel {
		kind = "duel"
	}
	pts := map[int]string{1: "single game", 2: "gammon", 3: "backgammon"}[g.Points]
	s := ufmt.Sprintf("[Game %d](%s) (%s): %s beat %s, %s, %s, %d turns",
		g.ID, gameURL(g.ID), kind, playerLink(seat(g, g.Winner)), playerLink(seat(g, g.Winner.Opponent())), pts, g.How, len(g.Turns))
	if g.Kind == Duel {
		s += ufmt.Sprintf(", +%d rating", g.EloDelta) // ufmt has no %+d
	}
	return s
}

func renderGame(g *Game, reveal string) string {
	var b strings.Builder
	kind := "Practice against the house"
	if g.Kind == Duel {
		kind = "Rated duel"
	}
	b.WriteString(ufmt.Sprintf("# Game %d\n\n%s. White: %s. Black: %s.\n\n", g.ID, kind, playerLink(g.White), playerLink(g.Black)))

	numbering := g.ToMove
	if g.Status != Playing {
		numbering = bg.White
	}
	d1, d2 := g.D1, g.D2
	var revealErr string
	if g.Kind == Duel && g.Status == Playing && reveal != "" {
		d1, d2, revealErr = DuelDice(g, reveal)
	}
	b.WriteString(bg.BoardImage(g.Pos, toMoveIfPlaying(g), d1, d2, numbering, "Backgammon board, game "+strconv.Itoa(g.ID)))
	b.WriteString("\n\n")
	b.WriteString(ufmt.Sprintf("Pips: White %d, Black %d. Borne off: White %d, Black %d.\n\n",
		g.Pos.Pips(bg.White), g.Pos.Pips(bg.Black), g.Pos.BorneOff(bg.White), g.Pos.BorneOff(bg.Black)))

	switch g.Status {
	case Open:
		b.WriteString(ufmt.Sprintf("Waiting for an opponent. [Join with the helper](%s).\n", helper("join="+strconv.Itoa(g.ID))))
		b.WriteString("\nThe creator can [cancel](" + txlink.NewLink("CancelDuel").AddArgs("id", strconv.Itoa(g.ID)).URL() + ").\n")
	case Cancelled:
		b.WriteString("This duel was cancelled before anyone joined.\n")
	case Finished:
		b.WriteString("**Game over.** " + resultLine(g) + "\n")
	case Playing:
		b.WriteString(renderTurn(g, d1, d2, reveal, revealErr))
	}

	b.WriteString("\n## Record\n\n")
	if len(g.Turns) == 0 {
		b.WriteString("No moves yet.\n")
	}
	for i, t := range g.Turns {
		b.WriteString(ufmt.Sprintf("%d. %s %d-%d: %s\n", i+1, t.Color.String(), t.D1, t.D2, t.Moves))
	}
	b.WriteString("\n[Back to the tavern](" + realmURL + ") · [Rules](" + realmURL + ":rules)\n")
	return b.String()
}

func toMoveIfPlaying(g *Game) bg.Color {
	if g.Status == Playing {
		return g.ToMove
	}
	return 0
}

func renderTurn(g *Game, d1, d2 int, reveal, revealErr string) string {
	var b strings.Builder
	who := playerLink(seat(g, g.ToMove))
	if g.Kind == Practice {
		b.WriteString(ufmt.Sprintf("**Your turn, White: you rolled %d-%d.** Point numbers on the board are yours. Pick a move (the coach lists its favourites first) or write your own:\n\n", d1, d2))
		b.WriteString(playLinks(g, d1, d2, coachPicks, ""))
		b.WriteString("\n[All legal moves](" + gameURL(g.ID) + "/plays) · [Type a move](" + txlink.NewLink("Play").AddArgs("id", strconv.Itoa(g.ID)).URL() + ") · [Resign](" + txlink.NewLink("Resign").AddArgs("id", strconv.Itoa(g.ID)).URL() + ")\n")
		return b.String()
	}

	b.WriteString(ufmt.Sprintf("**%s to move** (%s).", g.ToMove.String(), who))
	deadline := g.Updated.Add(g.MoveLimit)
	b.WriteString(" Move clock: until " + deadline.UTC().Format("2 Jan 15:04 UTC") + ".")
	if timedOut(g) {
		b.WriteString(" **The clock has run out:** the waiting player can [claim the game](" + txlink.NewLink("ClaimTimeout").AddArgs("id", strconv.Itoa(g.ID)).URL() + ").")
	}
	b.WriteString("\n\n")
	switch {
	case reveal == "":
		b.WriteString(ufmt.Sprintf("The dice are rolled when %s reveals the next link of their chain. Player to move: [open your move in the helper](%s).\n",
			g.ToMove.String(), helper("move="+strconv.Itoa(g.ID)+"&tip="+g.Tip[sideIndex(g.ToMove)])))
	case revealErr != "":
		b.WriteString("That link does not fit: " + revealErr + ".\n")
	default:
		b.WriteString(ufmt.Sprintf("With this link your dice are **%d-%d**. Pick your move:\n\n", d1, d2))
		b.WriteString(playLinks(g, d1, d2, coachPicks, reveal))
		b.WriteString("\n[All legal moves](" + gameURL(g.ID) + "/plays?reveal=" + reveal + ") · [Type a move](" + txlink.NewLink("Move").AddArgs("id", strconv.Itoa(g.ID), "reveal", reveal).URL() + ")\n")
	}
	b.WriteString("\n[Resign](" + txlink.NewLink("Resign").AddArgs("id", strconv.Itoa(g.ID)).URL() + ")\n")
	return b.String()
}

// playLinks lists up to k legal plays as one-click transaction links.
func playLinks(g *Game, d1, d2, k int, reveal string) string {
	plays := bg.TopPlays(g.Pos, g.ToMove, d1, d2, k)
	var b strings.Builder
	for _, p := range plays {
		b.WriteString("- [" + bg.Format(p.Moves) + "](" + playURL(g, p, reveal) + ")\n")
	}
	return b.String()
}

func playURL(g *Game, p bg.Play, reveal string) string {
	id := strconv.Itoa(g.ID)
	if g.Kind == Practice {
		return txlink.NewLink("Play").AddArgs("id", id, "moves", bg.Plain(p.Moves)).URL()
	}
	return txlink.NewLink("Move").AddArgs("id", id, "reveal", reveal, "moves", bg.Plain(p.Moves)).URL()
}

func renderAllPlays(g *Game, reveal string) string {
	if g.Status != Playing {
		return "# Game " + strconv.Itoa(g.ID) + " is not in play\n\n[Back to the game](" + gameURL(g.ID) + ")\n"
	}
	d1, d2 := g.D1, g.D2
	if g.Kind == Duel {
		var err string
		d1, d2, err = DuelDice(g, reveal)
		if err != "" {
			return "# Game " + strconv.Itoa(g.ID) + "\n\nOpen this page from the helper: " + err + ".\n"
		}
	}
	plays := bg.LegalPlays(g.Pos, g.ToMove, d1, d2)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Game %d: every legal move for %d-%d\n\n%s to move, %d distinct plays.\n\n", g.ID, d1, d2, g.ToMove.String(), len(plays)))
	for i, p := range plays {
		if i == 120 {
			b.WriteString("\n(first 120 shown; type any other move by hand)\n")
			break
		}
		b.WriteString("- [" + bg.Format(p.Moves) + "](" + playURL(g, p, reveal) + ")\n")
	}
	b.WriteString("\n[Back to the game](" + gameURL(g.ID) + ")\n")
	return b.String()
}

func renderPlayer(addr string) string {
	p := getPlayer(address(addr))
	if p == nil {
		return "# No such player\n\n[Back to the tavern](" + realmURL + ")\n"
	}
	var b strings.Builder
	b.WriteString("# Player " + short(p.Addr) + "\n\n")
	b.WriteString(ufmt.Sprintf("Rating **%d**. Rated duels: %d won, %d lost. Against the house: %d won, %d lost.\n\n## Games\n\n",
		p.Rating, p.Wins, p.Losses, p.HouseWins, p.HouseLosses))
	for i := len(p.Games) - 1; i >= 0 && i >= len(p.Games)-30; i-- {
		g := getGame(p.Games[i])
		if g == nil {
			continue
		}
		state := map[Status]string{Open: "open", Playing: "in play", Finished: "finished", Cancelled: "cancelled"}[g.Status]
		b.WriteString(ufmt.Sprintf("- [Game %d](%s): %s vs %s, %s\n", g.ID, gameURL(g.ID), playerLink(g.White), playerLink(g.Black), state))
	}
	b.WriteString("\n[Back to the tavern](" + realmURL + ")\n")
	return b.String()
}

func renderRules() string {
	return `# Rules, notation and dice

## The game
Standard backgammon. White moves from its 24-point down to its 1-point and bears off from its home board (points 1-6); Black does the same in its own numbering. The board always shows the point numbers of the side to move.

- Doubles are played four times.
- A checker on the bar must enter before anything else moves.
- A point held by two or more enemy checkers is closed; landing on a single enemy checker hits it to the bar.
- You must use both dice if you can. If only one can be used, you must use the larger one if possible. The realm checks this with a full move generator.
- Win by bearing off all fifteen. A **gammon** (2) if the loser bore off none, a **backgammon** (3) if the loser also still has a checker on the bar or in the winner's home board.

## Notation
From your own side: ` + "`24/18 13/11`" + `, ` + "`bar/22`" + `, ` + "`6/off`" + `, ` + "`8/5(2)`" + ` for the same move twice, ` + "`13/7/1`" + ` for one checker moving twice. A hit mark ` + "`*`" + ` is optional. Order does not matter as long as the moves can be played in some order. An empty move passes, and is accepted only when nothing can move.

## Practice dice
Practice games against the house roll their dice from public data (game, turn, player). They are uniform, but someone who reads the code can work them out in advance, so practice games are not rated.

## Duel dice
In a rated duel each player makes a **hash chain** in the helper page: a secret s, then sha256(s), sha256(sha256(s)), and so on. The last link (the commit) goes on chain when you open or join. On each of your moves you reveal the link before your previous one; the realm checks that sha256(new link) equals your previous link, so you can only ever reveal the one value you committed to.

Your dice for a turn are sha256(game, turn number, your new link, your opponent's last link), cut into two fair dice.

- You cannot steer your dice: your link was fixed before the game, and your opponent's link was fixed before yours was known.
- Your opponent cannot foresee your dice: they depend on a link only you know until you move.
- You know your own dice just before you move, as at a real table, and the move goes in the same transaction as the reveal: one transaction per turn, no oracle, no waiting for another block.
- Stalling does not help: the opponent can claim the game when the move clock runs out.

[Back to the tavern](` + realmURL + `)
`
}
