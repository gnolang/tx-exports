package council

import (
	"strings"
)

// Render draws the council hall. Path "" is the dashboard, "proposal/<id>"
// a single proposal, "help" the command reference.
func Render(path string) string {
	path = strings.Trim(path, "/")

	if path == "" {
		return renderDashboard()
	}
	if strings.HasPrefix(path, "proposal/") {
		var id int64
		ok := true
		rest := strings.TrimPrefix(path, "proposal/")
		if len(rest) == 0 {
			ok = false
		}
		for i := 0; i < len(rest); i++ {
			c := rest[i]
			if c < '0' || c > '9' {
				ok = false
				break
			}
			id = id*10 + int64(c-'0')
		}
		if !ok {
			return "# Council\n\nNo such proposal.\n"
		}
		return renderProposal(id)
	}
	if path == "help" {
		return renderHelp()
	}
	return "# Council\n\nUnknown page: " + esc(path) + "\n"
}

func renderDashboard() string {
	var b strings.Builder

	b.WriteString("# 🏛️ Tavern Council\n\n")
	b.WriteString("A treasury that only a passed proposal can spend. ")
	b.WriteString("Members stake GNOT for voting weight; every proposal carries a bond, ")
	b.WriteString("so a proposal that loses costs its proposer.\n\n")

	open, passedN, rejectedN, executedN := 0, 0, 0, 0
	for _, p := range proposals {
		switch p.Status {
		case StatusOpen:
			open++
		case StatusPassed:
			passedN++
		case StatusRejected:
			rejectedN++
		case StatusExecuted:
			executedN++
		}
	}

	b.WriteString("| treasury | members | proposals | open | passed | rejected | executed |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	b.WriteString("| " + gnot(treasury) +
		" | " + itoa(int64(len(members))) +
		" | " + itoa(int64(len(proposals))) +
		" | " + itoa(int64(open)) +
		" | " + itoa(int64(passedN)) +
		" | " + itoa(int64(rejectedN)) +
		" | " + itoa(int64(executedN)) + " |\n\n")

	if len(members) > 0 {
		b.WriteString("## Council seats\n\n")
		b.WriteString("| member | stake | voting weight |\n")
		b.WriteString("|---|---|---|\n")
		for _, m := range members {
			b.WriteString("| `" + shortAddr(m.Addr) + "` | " + gnot(m.Stake) + " | " + itoa(weightOf(m.Addr)) + " |\n")
		}
		b.WriteString("\n")
	}

	if len(proposals) == 0 {
		b.WriteString("_No proposals yet. Stake GNOT with `Join()`, then open one with `Propose()`._\n\n")
		b.WriteString("---\n\n")
		b.WriteString(renderParams())
		return b.String()
	}

	b.WriteString("## Proposals\n\n")
	b.WriteString("| id | proposal | asks | bond | yes | no | status |\n")
	b.WriteString("|---|---|---|---|---|---|---|\n")
	for i := len(proposals) - 1; i >= 0; i-- {
		p := proposals[i]
		b.WriteString("| " + itoa(p.ID))
		b.WriteString(" | " + esc(p.Title))
		b.WriteString(" | " + gnot(p.Amount) + " → `" + shortAddr(p.Recipient) + "`")
		b.WriteString(" | " + gnot(p.Bond))
		b.WriteString(" | " + itoa(p.Yes))
		b.WriteString(" | " + itoa(p.No))
		b.WriteString(" | " + statusLabel(p.Status))
		b.WriteString(" |\n")
	}

	b.WriteString("\n---\n\n")
	b.WriteString(renderParams())
	return b.String()
}

func renderParams() string {
	var b strings.Builder
	b.WriteString("## Rules\n\n")
	b.WriteString("- Seat: stake at least " + gnot(MinStake) + " with `Join()`.\n")
	b.WriteString("- Weight: stake ÷ " + gnot(MinStake) + ", capped at " + itoa(MaxWeight) + " per member.\n")
	b.WriteString("- Proposal bond: at least " + gnot(MinBond) + "; refunded on pass, kept by the treasury on reject.\n")
	b.WriteString("- Voting window: " + itoa(VotingBlocks) + " blocks from the moment it is opened.\n")
	b.WriteString("- Payout: `Finalize()` records the outcome, `Execute()` pays a passed proposal.\n\n")
	b.WriteString("Full command list: see the `help` page path.\n")
	return b.String()
}

func renderProposal(id int64) string {
	p, ok := GetProposal(id)
	if !ok {
		return "# Council\n\nNo such proposal.\n"
	}

	var b strings.Builder
	b.WriteString("# Proposal #" + itoa(p.ID) + " — " + esc(p.Title) + "\n\n")
	b.WriteString("**Status:** " + statusLabel(p.Status) + "  \n")
	b.WriteString("**Proposer:** `" + shortAddr(p.Proposer) + "`  \n")
	b.WriteString("**Pays:** " + gnot(p.Amount) + " to `" + shortAddr(p.Recipient) + "`  \n")
	b.WriteString("**Bond:** " + gnot(p.Bond) + "  \n")
	b.WriteString("**Voting closes at block:** " + itoa(p.EndsAt) + "  \n")
	b.WriteString("**Tally:** " + itoa(p.Yes) + " yes / " + itoa(p.No) + " no from " + itoa(p.Voters) + " voter(s)\n\n")

	if p.Detail != "" {
		b.WriteString("## Detail\n\n")
		b.WriteString(esc(p.Detail) + "\n\n")
	}

	if len(p.Votes) > 0 {
		b.WriteString("## Ballots\n\n")
		b.WriteString("| member | weight | vote |\n|---|---|---|\n")
		for _, v := range p.Votes {
			side := "no"
			if v.InFavor {
				side = "yes"
			}
			b.WriteString("| `" + shortAddr(v.Voter) + "` | " + itoa(v.Weight) + " | " + side + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("---\n\nBack to the dashboard: clear the path.\n")
	return b.String()
}

func renderHelp() string {
	var b strings.Builder
	b.WriteString("# 🏛️ Tavern Council — commands\n\n")
	b.WriteString("| function | send | what it does |\n|---|---|---|\n")
	b.WriteString("| `Join()` | GNOT | stake for a seat and voting weight |\n")
	b.WriteString("| `Leave()` | — | withdraw the whole stake |\n")
	b.WriteString("| `Donate()` | GNOT | fund the treasury without a seat |\n")
	b.WriteString("| `Propose(title, detail, recipient, amount)` | bond | open a treasury spend |\n")
	b.WriteString("| `Vote(id, inFavor)` | — | cast your weighted ballot |\n")
	b.WriteString("| `Finalize(id)` | — | close voting after the window |\n")
	b.WriteString("| `Execute(id)` | — | pay a passed proposal |\n")
	b.WriteString("| `Cancel(id)` | — | withdraw a proposal with no votes |\n\n")
	b.WriteString("Read-only: `GetProposal(id)`, `ProposalCount()`, `MemberCount()`, ")
	b.WriteString("`MemberStake(addr)`, `Treasury()`.\n\n")
	b.WriteString("The treasury can only leave through `Execute` (passed proposal) ")
	b.WriteString("or `Leave` (a member withdrawing their own stake).\n")
	return b.String()
}

// --- formatting --------------------------------------------------------

func gnot(ugnot int64) string {
	if ugnot <= 0 {
		return "0 GNOT"
	}
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return itoa(whole) + " GNOT"
	}
	s := itoa(frac + 1_000_000)[1:]
	s = strings.TrimRight(s, "0")
	return itoa(whole) + "." + s + " GNOT"
}

func statusLabel(s int) string {
	switch s {
	case StatusOpen:
		return "🟡 voting"
	case StatusRejected:
		return "❌ rejected"
	case StatusPassed:
		return "✅ passed"
	case StatusExecuted:
		return "💰 paid"
	case StatusCancelled:
		return "↩︎ withdrawn"
	}
	return "?"
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:6] + "…" + s[len(s)-4:]
	}
	return s
}

// esc neutralises markdown control characters so a title cannot inject
// tables, links or headings into the dashboard.
func esc(s string) string {
	out := strings.NewReplacer(
		"\\", "\\\\",
		"|", "\\|",
		"[", "\\[",
		"]", "\\]",
		"*", "\\*",
		"_", "\\_",
		"`", "\\`",
		"<", "&lt;",
		">", "&gt;",
		"\r", " ",
	).Replace(s)
	if len(out) > 400 {
		out = out[:400] + "…"
	}
	return out
}
