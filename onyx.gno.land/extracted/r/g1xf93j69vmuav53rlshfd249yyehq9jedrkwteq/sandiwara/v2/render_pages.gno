package sandiwara

// Rendering, part 2 of 3: the five pages.
//
// Each handler builds one markdown document. They read Game state and nothing
// else, so a page cannot disagree with the chain.

import (
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
	"gno.land/p/nt/ufmt/v0"
)

// --- handlers --------------------------------------------------------------

func lobbyHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder

	b.WriteString("# Sandiwara\n\n")
	b.WriteString("> The roles are sealed before the first night, and the dealer cannot rewrite them after the last.\n\n")
	b.WriteString("**" + honestyLine + "**\n\n")

	if gameCount() == 0 {
		b.WriteString("No tables yet. Open one with `NewGame`, then five to twelve players `Join`.\n")
		b.WriteString("\n[leaderboard](/r/" + selfPath() + "/leaderboard)\n")
		res.Write(b.String())
		return
	}

	b.WriteString("## Tables\n\n")
	b.WriteString("| # | title | seats | phase |\n")
	b.WriteString("|---|---|---|---|\n")
	for _, g := range games {
		b.WriteString("| " + strconv.FormatInt(g.ID, 10) + " | ")
		b.WriteString(sanitize.TableCell(g.Title))
		b.WriteString(" | " + strconv.Itoa(seatsFilled(g)) + "/" + strconv.Itoa(g.MaxPlyrs) + " | ")
		b.WriteString(g.Phase.String() + " |\n")
	}
	b.WriteString("\n")

	for _, g := range games {
		b.WriteString("### Table " + strconv.FormatInt(g.ID, 10) + ": " + sanitize.InlineText(g.Title) + "\n\n")
		b.WriteString(seatMap(g))
		b.WriteString("\n")
		b.WriteString(linkRow(g))
		b.WriteString("\n\n")
	}

	b.WriteString("[leaderboard](/r/" + selfPath() + "/leaderboard)\n")

	res.Write(b.String())
}

func boardHandler(res *mux.ResponseWriter, req *mux.Request) {
	g, ok := gameFromRequest(res, req)
	if !ok {
		return
	}

	var b strings.Builder
	b.WriteString("# " + sanitize.InlineText(g.Title) + "\n\n")
	b.WriteString("Table " + strconv.FormatInt(g.ID, 10) + " · phase **" + g.Phase.String() + "** · ")
	b.WriteString("dealer `" + shortAddr(g.Dealer) + "`\n\n")
	b.WriteString(seatMap(g))
	b.WriteString("\n\n")
	b.WriteString("## This phase\n\n")
	b.WriteString(phaseSummary(g))
	b.WriteString("\n\n")
	b.WriteString("## Seats\n\n")
	b.WriteString(seatGrid(g))
	b.WriteString("\n")
	if g.Phase == PhaseDone {
		b.WriteString(settlementTable(g))
		b.WriteString("\n")
	}
	b.WriteString(linkRow(g))
	b.WriteString("\n")

	res.Write(b.String())
}

func transcriptHandler(res *mux.ResponseWriter, req *mux.Request) {
	g, ok := gameFromRequest(res, req)
	if !ok {
		return
	}

	var b strings.Builder
	b.WriteString("# Transcript: " + sanitize.InlineText(g.Title) + "\n\n")
	b.WriteString("Table " + strconv.FormatInt(g.ID, 10) + " · phase **" + g.Phase.String() + "**\n\n")

	b.WriteString("## Phase log\n\n")
	if len(g.Transcript) == 0 {
		b.WriteString("_Nothing has happened yet._\n")
	}
	for _, line := range g.Transcript {
		b.WriteString("- " + sanitize.InlineText(line) + "\n")
	}
	b.WriteString("\n")

	b.WriteString("## Commitments and reveals\n\n")
	b.WriteString("| seat | player | night commitment | night action | vote commitment | vote target |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	for i := range g.Seats {
		s := &g.Seats[i]
		b.WriteString("| " + strconv.Itoa(i) + " | `" + shortAddr(s.Addr) + "` | ")
		b.WriteString(hexOrDash(s.NightCommit) + " | " + actionOrDash(s.NightAction) + " | ")
		b.WriteString(hexOrDash(s.VoteCommit) + " | " + actionOrDash(s.VoteTarget) + " |\n")
	}
	b.WriteString("\n")

	b.WriteString("## Verification\n\n")
	if g.Verdict == "" {
		b.WriteString("Not yet verified: the dealer has not opened the envelopes.\n")
	} else {
		b.WriteString("**" + sanitize.InlineText(g.Verdict) + "**\n")
	}

	b.WriteString("\n")
	b.WriteString(settlementTable(g))

	// The way back. Without it the transcript is a dead end: a visitor who
	// arrived from the board has no link to the board, the other two views, or
	// the lobby, and has to edit the URL by hand.
	b.WriteString("\n")
	b.WriteString(linkRow(g))
	b.WriteString("\n")

	res.Write(b.String())
}

// settlementTable is the receipt: what happened to each seat's stake and what
// it earned. It is one table because the two are decided together, at the one
// transition into DONE.
func settlementTable(g *Game) string {
	var b strings.Builder
	b.WriteString("## Stakes and EXP\n\n")
	if g.Phase != PhaseDone {
		b.WriteString("Nothing settles until the game reaches DONE. A stake is a refundable ")
		b.WriteString("deposit, not a wager: it comes back in full when the game ends, ")
		b.WriteString("unless the seat was marked absent.\n")
		return b.String()
	}

	b.WriteString("| seat | player | stake | outcome | EXP this game | EXP lifetime |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	for i := range g.Seats {
		s := &g.Seats[i]
		b.WriteString("| " + strconv.Itoa(i) + " | `" + shortAddr(s.Addr) + "` | ")
		b.WriteString(strconv.FormatInt(s.Stake, 10) + StakeDenom + " | ")
		switch {
		case s.StakeForfeited:
			b.WriteString("forfeited (absent) | ")
		case s.StakeSettled:
			b.WriteString("returned | ")
		default:
			b.WriteString("unsettled | ")
		}
		b.WriteString(strconv.Itoa(s.EXPEarned) + " | ")
		b.WriteString(strconv.Itoa(EXP(s.Addr)) + " |\n")
	}
	b.WriteString("\n")
	if g.Disputed {
		b.WriteString("The dealer disputed the record, so every stake was returned and no ")
		b.WriteString("EXP was awarded: EXP measures finished, verifiably-fair games.\n")
	}
	return b.String()
}

// leaderboardLimit caps how many rows the leaderboard prints. The ledger can
// grow without bound; the page should not.
const leaderboardLimit = 25

// leaderboardHandler renders lifetime EXP, highest first.
//
// EXP is shown with the cosmetics it unlocks, because those are the only things
// it can be spent on. There is deliberately no column for coins: EXP is not
// money and cannot become money.
func leaderboardHandler(res *mux.ResponseWriter, req *mux.Request) {
	var b strings.Builder
	b.WriteString("# Leaderboard\n\n")
	b.WriteString("Lifetime EXP. It records finished games whose dealer reveal verified; it ")
	b.WriteString("does not measure skill, and it cannot be bought, sold, or redeemed for coins.\n\n")

	rows, total := expTop(leaderboardLimit)
	if total == 0 {
		b.WriteString("Nobody has finished a game yet.\n\n")
		b.WriteString("[back to the tables](/r/" + selfPath() + ")\n")
		res.Write(b.String())
		return
	}

	b.WriteString("| # | player | EXP | card back | title |\n")
	b.WriteString("|---|---|---|---|---|\n")
	for i, r := range rows {
		c := cosmeticOfKey(r.Addr)
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + shortKey(r.Addr) + "` | ")
		b.WriteString(strconv.Itoa(r.EXP) + " | ")
		b.WriteString(sanitize.TableCell(c.CardBack) + " | ")
		if c.Title == "" {
			b.WriteString("— |\n")
		} else {
			b.WriteString(sanitize.TableCell(c.Title) + " |\n")
		}
	}
	b.WriteString("\n")

	b.WriteString("## What EXP buys\n\n")
	b.WriteString("- **" + strconv.Itoa(EXPNeededTitle) + " EXP** — set a display title on your seat (`SetTitle`).\n")
	b.WriteString("- **" + strconv.Itoa(EXPNeededCardBack) + " EXP** — choose a card back (`SetCardBack`).\n")
	b.WriteString("- **" + strconv.Itoa(EXPNeededCap) + " EXP** — open a table of up to ")
	b.WriteString(strconv.Itoa(MaxPlayersCeilEXP) + " seats instead of " + strconv.Itoa(MaxPlayersCeil) + ".\n\n")
	b.WriteString("All three are realm-native. None of them is money.\n\n")
	b.WriteString("[back to the tables](/r/" + selfPath() + ")\n")

	res.Write(b.String())
}

// shortKey truncates an address string the way shortAddr does, without needing
// an address value.
func shortKey(s string) string {
	if len(s) <= 10 {
		return s
	}
	return s[:10]
}

func verifyHandler(res *mux.ResponseWriter, req *mux.Request) {
	g, ok := gameFromRequest(res, req)
	if !ok {
		return
	}

	var b strings.Builder
	b.WriteString("# Verify: " + sanitize.InlineText(g.Title) + "\n\n")
	b.WriteString("A third party does not have to trust this realm's verdict. Everything needed to ")
	b.WriteString("recompute it is below.\n\n")

	b.WriteString("## The dealer's sealed commitment\n\n")
	if len(g.RoleRoot) == 0 {
		b.WriteString("_The role root has not been sealed yet._\n\n")
	} else {
		b.WriteString("```\nsealed root  " + fullHex(g.RoleRoot) + "\n```\n\n")
	}

	if len(g.Revealed) == 0 {
		b.WriteString("## Envelopes\n\n_The dealer has not revealed the envelopes yet._\n\n")
		b.WriteString(recomputeRecipe())
		b.WriteString("\n")
		b.WriteString(linkRow(g))
		b.WriteString("\n")
		res.Write(b.String())
		return
	}

	b.WriteString("## Revealed envelopes\n\n")
	b.WriteString("| seat | role | salt | leaf sha256(salt‖role) | verified |\n")
	b.WriteString("|---|---|---|---|---|\n")
	for i := range g.Revealed {
		e := &g.Revealed[i]
		b.WriteString("| " + strconv.Itoa(e.Index) + " | ")
		b.WriteString(sanitize.TableCell(e.Role) + " | `" + fullHex(e.Salt) + "` | ")
		b.WriteString("`" + fullHex(e.Leaf) + "` | ")
		if e.Verified {
			b.WriteString("yes |\n")
		} else {
			b.WriteString("no |\n")
		}
	}
	b.WriteString("\n")

	b.WriteString("## Verdict\n\n")
	b.WriteString("**" + sanitize.InlineText(g.Verdict) + "**\n\n")

	b.WriteString(recomputeRecipe())

	// Same way back as the transcript: the verify page is reachable from the
	// board, so it must be able to return there.
	b.WriteString("\n")
	b.WriteString(linkRow(g))
	b.WriteString("\n")

	res.Write(b.String())
}

// recomputeRecipe prints the exact steps a third party runs.
func recomputeRecipe() string {
	var b strings.Builder
	b.WriteString("## How to check this yourself\n\n")
	b.WriteString("1. For each seat `i`, compute `leaf_i = acak.Commit(salt_i, []byte(role_i))`, ")
	b.WriteString("which is `sha256(salt_i ‖ role_i)`.\n")
	b.WriteString("2. Build the tree over the leaves **in seat order**: `acak.NewTree(leaves)`.\n")
	b.WriteString("3. Compare `tree.Root()` with the sealed root printed above.\n")
	b.WriteString("4. For a single seat: `aunts, total := tree.Prove(i)` then ")
	b.WriteString("`acak.Verify(root, leaf_i, i, total, aunts)`.\n\n")
	b.WriteString("If step 3 does not match, the dealer changed the role map after sealing it. ")
	b.WriteString("That is what `DealerDisputed` records, permanently, in this realm's state.\n")
	return b.String()
}

// phaseSummary is one paragraph of plain prose about the current phase.
func phaseSummary(g *Game) string {
	switch g.Phase {
	case PhaseLobby:
		return ufmt.Sprintf("%d of %d minimum seats filled. The dealer seals the role map when the table is ready.",
			seatsFilled(g), g.MinPlyrs)
	case PhaseSeal:
		return "The lobby is closed."
	case PhaseNight:
		return ufmt.Sprintf("%d of %d living players have committed a night action. Nothing they did is public until they reveal.",
			g.CountActed(PhaseNight), g.LivingCount())
	case PhaseDawn:
		return "The night has resolved. Voting opens."
	case PhaseVote:
		return ufmt.Sprintf("%d of %d living players have committed a vote.",
			g.CountActed(PhaseVote), g.LivingCount())
	case PhaseReveal:
		return "Voting is closed. The dealer must now open every role envelope."
	case PhaseDone:
		if g.Disputed {
			return "**The dealer disputed the record: the revealed envelopes do not match the sealed root.**"
		}
		return "The game is over and the transcript is final."
	}
	return ""
}
