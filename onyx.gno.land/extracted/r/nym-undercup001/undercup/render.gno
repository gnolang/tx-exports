package undercup

import (
	"sort"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nym-undercup001/cup"
	ld "gno.land/p/nym-undercup001/liarsdice"
)

// PlayURL is the web client.
const PlayURL = "https://undercup.tameimpala.workers.dev"

const self = "/r/nym-undercup001/undercup"

// Render serves the realm's pages on gnoweb:
//
//	""                  lobby: open tables, games in play, recent results
//	"table/ID"          one table, its seats, bids and lifted cups
//	"table/ID/round/N"  how to re-check round N of a table by hand
//	"how"               why the dice stay hidden
//	"leaders"           the leaderboard
//
// Every path segment is parsed as a number or matched exactly, so no input
// from the path is ever written back into the page.
func Render(path string) string {
	parts := strings.Split(path, "/")
	switch {
	case path == "":
		return renderHome()
	case path == "how":
		return renderHow()
	case path == "leaders":
		return renderLeaders()
	case len(parts) == 2 && parts[0] == "table":
		if t := tableFromPath(parts[1]); t != nil {
			return renderTable(t)
		}
	case len(parts) == 4 && parts[0] == "table" && parts[2] == "round":
		t := tableFromPath(parts[1])
		n, err := strconv.Atoi(parts[3])
		if t != nil && err == nil && n >= 1 && n <= len(t.Rounds) {
			return renderRound(t, t.Rounds[n-1], n)
		}
	}
	return "No such table."
}

func tableFromPath(s string) *Table {
	id, err := strconv.Atoi(s)
	if err != nil || id < 1 {
		return nil
	}
	v := tables.Get(key(id))
	if v == nil {
		return nil
	}
	return v.(*Table)
}

func link(text, path string) string {
	return "[" + text + "](" + self + ":" + path + ")"
}

func tableLink(id int) string {
	return link("Table "+strconv.Itoa(id), "table/"+strconv.Itoa(id))
}

func short(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func who(a address) string {
	return "[" + short(a) + "](/u/" + a.String() + ")"
}

func gnot(ugnot int64) string {
	if ugnot == 0 {
		return "free"
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	f = strings.TrimRight(f, "0")
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}

func clock(secs int64) string {
	switch {
	case secs%86400 == 0:
		return strconv.FormatInt(secs/86400, 10) + "d"
	case secs%3600 == 0:
		return strconv.FormatInt(secs/3600, 10) + "h"
	case secs%60 == 0:
		return strconv.FormatInt(secs/60, 10) + "m"
	}
	return strconv.FormatInt(secs, 10) + "s"
}

func bidText(b ld.Bid) string {
	if b.IsZero() {
		return "no bid yet"
	}
	return strconv.Itoa(b.Qty) + " × " + strconv.Itoa(b.Face) + "s"
}

func when(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04:05 UTC")
}

func renderHome() string {
	var sb strings.Builder
	sb.WriteString("# Undercup\n\n")
	sb.WriteString("Liar's dice on gno.land, with dice nobody can see. Everything a blockchain stores is public, ")
	sb.WriteString("so this realm never stores a hand: each player commits to a hash chain when they sit down, ")
	sb.WriteString("and their dice only appear on chain when the cups are lifted.\n\n")
	sb.WriteString("**[Play in your browser](" + PlayURL + ")** · " + link("How the cups stay closed", "how") + " · " + link("Leaderboard", "leaders") + "\n\n")

	var open, playing []*Table
	live.Iterate("", "", func(k string, _ any) bool {
		t := tables.Get(k).(*Table)
		if t.Phase == Seating {
			open = append(open, t)
		} else {
			playing = append(playing, t)
		}
		return false
	})

	sb.WriteString("## Open tables\n\n")
	if len(open) == 0 {
		sb.WriteString("No open tables. Open one from the [web client](" + PlayURL + ").\n\n")
	} else {
		sb.WriteString("| Table | Buy-in | Seated | Dice each | Clock | Host |\n|---|---|---|---|---|---|\n")
		for _, t := range open {
			sb.WriteString("| " + tableLink(t.ID) + " | " + gnot(t.BuyIn) + " | " +
				strconv.Itoa(len(t.Seats)) + "/" + strconv.Itoa(t.MaxSeats) + " | " +
				strconv.Itoa(t.StartDice) + " | " + clock(t.TurnSecs) + " | " + who(t.Host) + " |\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Games in play\n\n")
	if len(playing) == 0 {
		sb.WriteString("None right now.\n\n")
	} else {
		sb.WriteString("| Table | Round | Players | Dice left | Pot | Phase |\n|---|---|---|---|---|---|\n")
		for _, t := range playing {
			sb.WriteString("| " + tableLink(t.ID) + " | " + strconv.Itoa(t.Round) + " | " +
				strconv.Itoa(len(t.InHand())) + " | " + strconv.Itoa(t.TotalDice()) + " | " +
				gnot(t.Pot) + " | " + t.Phase.String() + " |\n")
		}
		sb.WriteString("\n")
	}

	sb.WriteString("## Recently finished\n\n")
	n := 0
	var rows strings.Builder
	tables.ReverseIterate("", "", func(_ string, v any) bool {
		t := v.(*Table)
		if t.Phase != Over || t.Winner < 0 {
			return false
		}
		pot := t.BuyIn * int64(len(t.Seats))
		rows.WriteString("| " + tableLink(t.ID) + " | " + who(t.Seats[t.Winner].Player) + " | " +
			strconv.Itoa(len(t.Seats)) + " | " + strconv.Itoa(len(t.Rounds)) + " | " + gnot(pot) + " |\n")
		n++
		return n >= 10
	})
	if n == 0 {
		sb.WriteString("No finished games yet.\n")
	} else {
		sb.WriteString("| Table | Winner | Players | Rounds | Pot |\n|---|---|---|---|---|\n")
		sb.WriteString(rows.String())
	}
	return sb.String()
}

func renderTable(t *Table) string {
	var sb strings.Builder
	sb.WriteString("# Table " + strconv.Itoa(t.ID) + "\n\n")
	sb.WriteString("**" + phaseLine(t) + "**\n\n")
	pot := "pot " + gnot(t.Pot)
	if t.Phase == Over && t.Winner >= 0 && t.BuyIn > 0 {
		pot = gnot(t.BuyIn*int64(len(t.Seats))) + " paid to seat " + strconv.Itoa(t.Winner+1)
	}
	sb.WriteString("Buy-in " + gnot(t.BuyIn) + " · " + pot + " · " +
		strconv.Itoa(t.StartDice) + " dice each · " + clock(t.TurnSecs) + " per turn · opened by " + who(t.Host) + "\n\n")

	sb.WriteString("| Seat | Player | Cup | |\n|---|---|---|---|\n")
	for i, s := range t.Seats {
		cupText := cupImage(s.Dice)
		note := ""
		switch {
		case !s.in():
			cupText = "—"
			note = "out: " + outText(s.Out)
		case t.Phase == Over && t.Winner == i:
			note = "winner"
		case t.Phase == Bidding && t.Turn == i:
			note = "to bid or call"
		case (t.Phase == Shaking || t.Phase == Lifting) && !s.Shown:
			note = "to reveal"
		case (t.Phase == Shaking || t.Phase == Lifting) && s.Shown:
			note = "revealed"
		}
		sb.WriteString("| " + strconv.Itoa(i+1) + " | " + who(s.Player) + " | " + cupText + " | " + note + " |\n")
	}
	sb.WriteString("\n")

	if t.Phase == Bidding || t.Phase == Lifting {
		bid := t.CurrentBid()
		sb.WriteString("**Bid:** " + bidText(bid))
		if !bid.IsZero() {
			sb.WriteString(" " + faceImage(bid.Face))
		}
		if t.Bidder >= 0 {
			sb.WriteString(" by seat " + strconv.Itoa(t.Bidder+1))
		}
		sb.WriteString(" · " + strconv.Itoa(t.TotalDice()) + " dice on the table, 1s are wild\n\n")
		if bids := t.BidList(); len(bids) > 0 {
			sb.WriteString("Bids this round: ")
			for k, b := range bids {
				if k > 0 {
					sb.WriteString(" → ")
				}
				sb.WriteString("seat " + strconv.Itoa(b.Seat+1) + " " + bidText(b.Bid))
			}
			sb.WriteString("\n\n")
		}
	}
	if t.Phase != Seating && t.Phase != Over {
		sb.WriteString("Clock runs out at " + when(t.Deadline) + ". After that anyone may call `Nudge(" +
			strconv.Itoa(t.ID) + ")` and whoever the table is waiting for is out.\n\n")
	}
	if t.Phase == Over && t.End != Playing {
		sb.WriteString("Game over: " + endText(t.End) + ".\n\n")
	}

	if len(t.Rounds) > 0 {
		sb.WriteString("## Lifted cups\n\n")
		for k := len(t.Rounds) - 1; k >= 0; k-- {
			r := t.Rounds[k]
			sb.WriteString("### Round " + strconv.Itoa(r.Round) + "\n\n")
			sb.WriteString(roundSummary(r) + " " + link("Check it yourself", "table/"+strconv.Itoa(t.ID)+"/round/"+strconv.Itoa(k+1)) + "\n\n")
			if r.Hands != "" {
				for i := range t.Seats {
					if h := r.HandOf(i); h != nil {
						sb.WriteString("- seat " + strconv.Itoa(i+1) + ": " + diceImage(h, r.BidFace) + "\n")
					}
				}
				sb.WriteString("\n")
			}
		}
	}
	sb.WriteString("[Play this table](" + PlayURL + "/#/table/" + strconv.Itoa(t.ID) + ") · " + link("Lobby", "") + "\n")
	return sb.String()
}

func phaseLine(t *Table) string {
	switch t.Phase {
	case Seating:
		return "Waiting for players: " + strconv.Itoa(len(t.Seats)) + " of " + strconv.Itoa(t.MaxSeats) + " seated"
	case Shaking:
		return "Shaking the cups: every player reveals their first link"
	case Bidding:
		return "Round " + strconv.Itoa(t.Round) + ": seat " + strconv.Itoa(t.Turn+1) + " to bid or call"
	case Lifting:
		return "Round " + strconv.Itoa(t.Round) + ": seat " + strconv.Itoa(t.Caller+1) + " called the bid a lie, cups are lifting"
	}
	if t.Winner >= 0 {
		return "Won by seat " + strconv.Itoa(t.Winner+1)
	}
	return "Closed"
}

func roundSummary(r *RoundLog) string {
	if r.Loser < 0 {
		return "Void: " + strings.TrimPrefix(resultText(r.Result), "void: ") + "."
	}
	return "Seat " + strconv.Itoa(r.Caller+1) + " called seat " + strconv.Itoa(r.Bidder+1) + "'s " + bidText(r.CalledBid()) +
		". There were " + strconv.Itoa(r.Count) + ", so " + resultText(r.Result) + " and seat " + strconv.Itoa(r.Loser+1) + " lost a die."
}

func renderRound(t *Table, r *RoundLog, n int) string {
	var sb strings.Builder
	sb.WriteString("# Table " + strconv.Itoa(t.ID) + ", round " + strconv.Itoa(r.Round) + "\n\n")
	sb.WriteString(roundSummary(r) + "\n\n")
	sb.WriteString("Everything below can be recomputed from public data. Nothing here depends on trusting this realm.\n\n")
	sb.WriteString("**Salt** of this round, made from the links every player revealed at the end of the round before " +
		"(or while shaking, for round 1), labelled `" + t.label(r.Round) + "`:\n\n`" + cup.Encode([]byte(r.Salt)) + "`\n\n")
	if r.Hands == "" {
		sb.WriteString("No cups were lifted in this round.\n\n")
	} else {
		sb.WriteString("| Seat | Revealed link | Dice |\n|---|---|---|\n")
		for i := range t.Seats {
			l := r.LinkOf(i)
			if l == nil {
				continue
			}
			sb.WriteString("| " + strconv.Itoa(i+1) + " | `" + cup.Encode(l) + "` | " + diceImage(r.HandOf(i), r.BidFace) + " |\n")
		}
		sb.WriteString("\n")
	}
	sb.WriteString("To check a hand: `sha256(link)` must equal the player's link before it (the chain tip they " +
		"published when they sat down, walking forward), and the dice are `cup.Roll(link, salt, n)`: bytes of " +
		"`sha256(link ‖ salt ‖ counter)`, skipping bytes from 252 up, each `byte % 6 + 1`. " +
		"See [gno.land/p/nym-undercup001/cup](/p/nym-undercup001/cup).\n\n")
	if bids := decodeBids(r.Bids); len(bids) > 0 {
		sb.WriteString("Bids: ")
		for k, b := range bids {
			if k > 0 {
				sb.WriteString(" → ")
			}
			sb.WriteString("seat " + strconv.Itoa(b.Seat+1) + " " + bidText(b.Bid))
		}
		sb.WriteString("\n\n")
	}
	sb.WriteString(link("Back to table "+strconv.Itoa(t.ID), "table/"+strconv.Itoa(t.ID)) + "\n")
	return sb.String()
}

func renderHow() string {
	return `# How the cups stay closed

Everything a blockchain stores is public, so a realm cannot keep a secret for you. Undercup keeps your
dice secret anyway, with no dealer and nobody to trust.

1. **Sit down.** Your browser picks a random seed and builds a chain of hashes from it:
   each link is the sha256 of the next one. You publish only the first link, the *tip*.
2. **Shake.** Everyone reveals their next link. Anyone can check it: its sha256 is the tip.
   Those links are mixed into a *salt* for round 1.
3. **Roll, privately.** Your dice for the round come from your *next* link and the salt.
   Your browser can work them out. Nobody else can, because that link is still hidden.
4. **Bid or call.** Bid how many dice on the whole table show a face (1s are wild), or call the last bid a lie.
5. **Lift.** On a call, everyone reveals that next link. The realm rolls every hand from it, counts,
   and takes a die from whoever was wrong. The same links salt the next round.

Why it holds:

- **You cannot choose your dice.** Your whole chain was fixed when you sat down, and the salt comes
  from other players' links that were hidden then.
- **Nobody can peek.** Knowing a link tells you nothing about the link after it.
- **Nobody can stall to win.** Every turn has a clock. Run it out and anyone can ` + "`Nudge`" + ` you off the table.

The hash chain and the roll live in the reusable package [cup](/p/nym-undercup001/cup), and the bidding rules in
[liarsdice](/p/nym-undercup001/liarsdice). Any game with hidden random hands can import them.

` + link("Back to the lobby", "")
}

type leader struct {
	addr string
	st   *Stats
}

// byRank orders players by wins, then by lies caught, then by address.
type byRank []leader

func (r byRank) Len() int      { return len(r) }
func (r byRank) Swap(i, j int) { r[i], r[j] = r[j], r[i] }
func (r byRank) Less(i, j int) bool {
	a, b := r[i].st, r[j].st
	if a.Wins != b.Wins {
		return a.Wins > b.Wins
	}
	if a.CallsRight != b.CallsRight {
		return a.CallsRight > b.CallsRight
	}
	return r[i].addr < r[j].addr
}

func renderLeaders() string {
	var rows []leader
	stats.Iterate("", "", func(k string, v any) bool {
		rows = append(rows, leader{k, v.(*Stats)})
		return false
	})
	sort.Sort(byRank(rows))
	var sb strings.Builder
	sb.WriteString("# Leaderboard\n\n")
	if len(rows) == 0 {
		sb.WriteString("Nobody has played yet.\n\n" + link("Back to the lobby", "") + "\n")
		return sb.String()
	}
	sb.WriteString("| # | Player | Wins | Games | Lies caught | Caught lying | Bids | Won |\n|---|---|---|---|---|---|---|---|\n")
	for i, r := range rows {
		if i == 25 {
			break
		}
		a := address(r.addr)
		sb.WriteString("| " + strconv.Itoa(i+1) + " | " + who(a) + " | " + strconv.Itoa(r.st.Wins) + " | " +
			strconv.Itoa(r.st.Games) + " | " + strconv.Itoa(r.st.CallsRight) + "/" + strconv.Itoa(r.st.Calls) + " | " +
			strconv.Itoa(r.st.Caught) + " | " + strconv.Itoa(r.st.Bids) + " | " + gnot(r.st.Won) + " |\n")
	}
	sb.WriteString("\n" + link("Back to the lobby", "") + "\n")
	return sb.String()
}
