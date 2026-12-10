// Render pages for gnoweb. The board is readable without a wallet:
//
//	/            board (open / claimed / done) + stats
//	/bounty/<id> one bounty, its status and proof
//	/help        how the board works
//
// All user-supplied text (titles, descriptions, proofs) is escaped
// before it reaches the markdown output, so it cannot inject structure.
package tavernbounties

import (
	"strconv"
	"strings"
)

// Render renders the gnoweb page for path.
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 2 && parts[0] == "bounty" {
		if id, err := strconv.ParseUint(parts[1], 10, 64); err == nil {
			return renderBounty(id)
		}
		return renderNotFound("bounty not found")
	}
	if len(parts) == 1 && parts[0] == "help" {
		return renderHelp()
	}
	return renderBoard()
}

func renderBoard() string {
	s := boardStats()
	var b strings.Builder
	b.WriteString("# Tavern Bounties\n\n")
	b.WriteString("A bounty board with real escrow. Post a job, lock the reward in ugnot, ")
	b.WriteString("and the realm pays the hunter automatically when the work is accepted.\n\n")
	b.WriteString("## Stats\n\n")
	b.WriteString("- total bounties: " + strconv.FormatUint(s.Total, 10) + "\n")
	b.WriteString("- open: " + strconv.FormatUint(s.Open, 10) + "\n")
	b.WriteString("- claimed / awaiting review: " + strconv.FormatUint(s.Claimed, 10) + "\n")
	b.WriteString("- done: " + strconv.FormatUint(s.Done, 10) + "\n")
	b.WriteString("- cancelled: " + strconv.FormatUint(s.Cancelled, 10) + "\n")
	b.WriteString("- ugnot locked in escrow: " + strconv.FormatInt(s.Locked, 10) + "\n\n")
	b.WriteString("## Board\n\n")
	list := listBounties()
	if len(list) == 0 {
		b.WriteString("No bounties yet. Be the first to post one.\n")
		return b.String()
	}
	for _, bounty := range list {
		b.WriteString("### #" + strconv.FormatUint(bounty.ID, 10) + " " + escapeText(bounty.Title) + "\n\n")
		b.WriteString("- status: " + StatusName(bounty.Status) + "\n")
		b.WriteString("- reward: " + strconv.FormatInt(bounty.Reward, 10) + " ugnot\n")
		b.WriteString("- poster: " + string(bounty.Poster) + "\n")
		if bounty.Hunter != "" {
			b.WriteString("- hunter: " + string(bounty.Hunter) + "\n")
		}
		b.WriteString("- deadline (block): " + strconv.FormatInt(bounty.Deadline, 10) + "\n")
		b.WriteString("- detail: /bounty/" + strconv.FormatUint(bounty.ID, 10) + "\n\n")
	}
	return b.String()
}

func renderBounty(id uint64) string {
	b, ok := bounties[id]
	if !ok {
		return renderNotFound("bounty not found")
	}
	var s strings.Builder
	s.WriteString("# Bounty #" + strconv.FormatUint(b.ID, 10) + " — " + escapeText(b.Title) + "\n\n")
	s.WriteString("- status: " + StatusName(b.Status) + "\n")
	s.WriteString("- reward: " + strconv.FormatInt(b.Reward, 10) + " ugnot\n")
	s.WriteString("- poster: " + string(b.Poster) + "\n")
	if b.Hunter != "" {
		s.WriteString("- hunter: " + string(b.Hunter) + "\n")
	}
	s.WriteString("- deadline (block): " + strconv.FormatInt(b.Deadline, 10) + "\n\n")
	s.WriteString("## Description\n\n" + escapeText(b.Description) + "\n\n")
	if b.Proof != "" {
		s.WriteString("## Proof submitted\n\n" + escapeText(b.Proof) + "\n\n")
	}
	s.WriteString("[back to the board](/) · [how it works](/help)\n")
	return s.String()
}

func renderHelp() string {
	return `# How Tavern Bounties works

1. **Post** — call PostBounty with a title, a description, a reward
   (ugnot) and a deadline in blocks. Send exactly the reward with the
   call; the realm locks it in escrow.
2. **Claim** — a hunter calls ClaimBounty. The poster cannot claim
   their own bounty.
3. **Proof** — the hunter calls SubmitProof before the deadline block.
4. **Release** — the poster calls ReleaseBounty. The realm pays the
   hunter the full reward automatically.
5. **Cancel** — the poster can call CancelBounty while the bounty is
   still open and gets a full refund.
6. **Timeout** — if the poster stays silent after proof was submitted,
   the hunter calls ClaimTimeout once the deadline block has passed
   and gets paid anyway.

No one but the realm can touch the escrowed coins. Every step is a
transaction on Gno.land; the board above is the live state.

[back to the board](/)
`
}

func renderNotFound(msg string) string {
	return "# Not found\n\n" + msg + "\n\n[back to the board](/)\n"
}

// escapeText backslash-escapes markdown-special characters so
// user-supplied text cannot inject headings, links, or other structure
// into Render output. Vendored here (no external package dependency) so
// the realm deploys on any chain without extra packages.
func escapeText(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '#', '+', '-', '.', '!', '|', '<', '>':
			b.WriteByte('\\')
			b.WriteRune(r)
		default:
			b.WriteRune(r)
		}
	}
	return b.String()
}
