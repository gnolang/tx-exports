package tavernboard

import "strconv"

// Render shows the board. "" is the whole board, "bounty/<id>" is one
// bounty with its claims. Every caller-supplied string is escaped before
// it is rendered: Render output is markdown that gnoweb parses, so an
// unescaped string could plant a link, an image beacon or page chrome.
func Render(path string) string {
	if path == "" {
		return renderBoard()
	}
	if len(path) > 7 && path[:7] == "bounty/" {
		id, err := strconv.Atoi(path[7:])
		if err != nil {
			return "# Tavern Bounty Board\n\nBad bounty id."
		}
		return renderBounty(int64(id))
	}
	return "# Tavern Bounty Board\n\nUnknown page. Go back to the [board](.)."
}

func renderBoard() string {
	out := "# Tavern Bounty Board\n\n"
	out += "Post a task, lock a GNOT reward in escrow, and pay the hunter who proves the work. "
	out += "Rewards only leave this realm two ways: `ApproveClaim` pays the hunter, `CancelBounty` refunds the poster.\n\n"
	out += "Escrow held: " + formatGNOT(EscrowBalance()) + " (" + strconv.FormatInt(EscrowBalance(), 10) + " ugnot)\n\n"

	out += "## Open bounties\n\n"
	open := 0
	for i := len(bounties) - 1; i >= 0 && open < MaxRows; i-- {
		b := bounties[i]
		if b.Status != StatusOpen {
			continue
		}
		open++
		out += "- [#" + strconv.FormatInt(b.ID, 10) + " " + sanitize(b.Title) + "](bounty/" + strconv.FormatInt(b.ID, 10) + ") — " + formatGNOT(b.Reward) + " — by `" + string(b.Poster) + "`\n"
	}
	if open == 0 {
		out += "_No open bounties yet. Post the first one: `PostBounty` with `--send <reward>ugnot`._\n"
	}

	out += "\n## Recently closed\n\n"
	closed := 0
	for i := len(bounties) - 1; i >= 0 && closed < 10; i-- {
		b := bounties[i]
		if b.Status == StatusOpen {
			continue
		}
		closed++
		out += "- [#" + strconv.FormatInt(b.ID, 10) + " " + sanitize(b.Title) + "](bounty/" + strconv.FormatInt(b.ID, 10) + ") — " + formatGNOT(b.Reward) + " — " + b.Status + "\n"
	}
	if closed == 0 {
		out += "_Nothing closed yet._\n"
	}

	out += "\n## How it works\n\n"
	out += "1. **Post** — `PostBounty(title, description)` with `--send <reward>ugnot` (min 0.1 GNOT).\n"
	out += "2. **Claim** — a hunter calls `SubmitClaim(bountyID, proof, note)` with a link or text proof.\n"
	out += "3. **Decide** — the poster calls `ApproveClaim(bountyID, claimID)` to pay the hunter, `RejectClaim` to refuse one claim, or `CancelBounty` to refund the escrow and close.\n"
	out += "\nOnly the poster can approve, reject or cancel. The poster cannot claim their own bounty.\n"
	return out
}

func renderBounty(id int64) string {
	b := findBounty(id)
	out := "# Bounty #" + strconv.FormatInt(b.ID, 10) + ": " + sanitize(b.Title) + "\n\n"
	out += "- **Status:** " + b.Status + "\n"
	out += "- **Reward:** " + formatGNOT(b.Reward) + " (" + strconv.FormatInt(b.Reward, 10) + " ugnot)\n"
	out += "- **Poster:** `" + string(b.Poster) + "`\n\n"
	out += sanitize(b.Description) + "\n\n"
	out += "## Claims\n\n"
	shown := 0
	for i := range claims {
		c := claims[i]
		if c.BountyID != id {
			continue
		}
		shown++
		out += "- **Claim #" + strconv.FormatInt(c.ID, 10) + "** (" + c.Status + ") by `" + string(c.Hunter) + "`\n"
		out += "  - Proof: " + sanitize(c.Proof) + "\n"
		if c.Note != "" {
			out += "  - Note: " + sanitize(c.Note) + "\n"
		}
	}
	if shown == 0 {
		out += "_No claims yet._\n"
	}
	out += "\n[Back to the board](.)\n"
	return out
}

// sanitize escapes caller-supplied text for safe markdown rendering.
func sanitize(s string) string {
	out := ""
	for _, r := range s {
		switch r {
		case '&':
			out += "&amp;"
		case '<':
			out += "&lt;"
		case '>':
			out += "&gt;"
		case '`':
			out += "'"
		case '\n':
			out += " "
		case '\r':
			out += " "
		default:
			out += string(r)
		}
	}
	return out
}

// formatGNOT renders an ugnot amount as GNOT, e.g. 5000000 -> "5 GNOT",
// 100000 -> "0.1 GNOT", 1234567 -> "1.234567 GNOT".
func formatGNOT(amt int64) string {
	whole := amt / 1000000
	frac := amt % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	for len(fracStr) > 0 && fracStr[len(fracStr)-1] == '0' {
		fracStr = fracStr[:len(fracStr)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}
