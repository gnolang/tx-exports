package hall

import (
	"strings"
)

// Render draws the council hall.
//
//	""            dashboard
//	"proposal/N"  one proposal with its ballots and reasons
//	"members"     the seating chart and the delegation graph
//	"help"        command reference
func Render(path string) string {
	path = strings.Trim(path, "/")

	if path == "" {
		return renderDashboard()
	}
	if path == "members" {
		return renderMembers()
	}
	if path == "help" {
		return renderHelp()
	}
	if strings.HasPrefix(path, "proposal/") {
		rest := strings.TrimPrefix(path, "proposal/")
		id, ok := parseID(rest)
		if !ok {
			return "# 🍺 Council\n\n> No such proposal.\n"
		}
		return renderProposal(id)
	}
	return "# 🍺 Council\n\n> Unknown page: `" + esc(path) + "`\n"
}

func renderDashboard() string {
	var b strings.Builder

	b.WriteString("# 🍺 Tavern Council\n\n")
	b.WriteString("> **The treasury only moves when the room agrees.** ")
	b.WriteString("Stake GNOT for a seat, hand your weight to someone sharper than you ")
	b.WriteString("if you want, and every proposal costs its author a bond to open.\n\n")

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

	b.WriteString("### The strongbox\n\n")
	b.WriteString("| 💰 treasury | 🪑 seats | 🗳️ staked | 🎁 donated | 🔒 bonded |\n")
	b.WriteString("|--:|--:|--:|--:|--:|\n")
	b.WriteString("| **" + gnot(treasury) + "** | **" + itoa(int64(len(members))) + "** | ")
	b.WriteString(gnot(StakedTotal()) + " | " + gnot(donated) + " | " + gnot(bonded) + " |\n\n")

	b.WriteString("### The board\n\n")
	b.WriteString("| |\n|---|\n")
	b.WriteString("| 🟡 open **" + itoa(int64(open)) + "** · ✅ passed **" + itoa(int64(passedN)) +
		"** · ❌ rejected **" + itoa(int64(rejectedN)) + "** · 💸 paid **" + itoa(int64(executedN)) + "** |\n\n")

	if len(proposals) == 0 {
		b.WriteString("_The board is empty. Stake with `Join()`, then open one with `Propose()`._\n\n")
		b.WriteString("---\n\n")
		b.WriteString(renderRules())
		return b.String()
	}

	b.WriteString("### Proposals\n\n")
	for i := len(proposals) - 1; i >= 0; i-- {
		p := proposals[i]
		b.WriteString("#### " + statusBadge(p.Status) + " #" + itoa(p.ID) + " — " + esc(p.Title) + "\n\n")
		b.WriteString("| asks | proposer | bond |\n")
		b.WriteString("|---|---|---|\n")
		b.WriteString("| " + gnot(p.Amount) + " → `" + shortAddr(p.Recipient) + "` | `" + shortAddr(p.Proposer) +
			"` | " + gnot(p.Bond) + " |\n\n")
		b.WriteString(tallyBar(p.Yes, p.No) + "\n\n")
		b.WriteString("_" + itoa(p.Yes) + " for · " + itoa(p.No) + " against · " + itoa(p.Voters) + " ballot(s)_\n\n")
	}

	b.WriteString("---\n\n")
	b.WriteString(renderRules())
	return b.String()
}

func renderProposal(id int64) string {
	p, ok := GetProposal(id)
	if !ok {
		return "# 🍺 Council\n\n> No such proposal.\n"
	}

	var b strings.Builder

	b.WriteString("# " + statusBadge(p.Status) + " Proposal #" + itoa(p.ID) + "\n\n")
	b.WriteString("## " + esc(p.Title) + "\n\n")

	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| 💸 pays | **" + gnot(p.Amount) + "** to `" + shortAddr(p.Recipient) + "` |\n")
	b.WriteString("| 🙋 proposer | `" + shortAddr(p.Proposer) + "` |\n")
	b.WriteString("| 🔒 bond | " + gnot(p.Bond) + " _(returned on pass, kept on reject)_ |\n")
	b.WriteString("| 📜 opened at block | " + itoa(p.OpenedAt) + " |\n")
	b.WriteString("| ⏳ voting closes at block | " + itoa(p.EndsAt) + " |\n")
	b.WriteString("| 🗳️ ballots | " + itoa(p.Voters) + " of " + itoa(int64(votingSeats())) + " voting seat(s) |\n\n")

	b.WriteString("### Tally\n\n")
	b.WriteString(tallyBar(p.Yes, p.No) + "\n\n")
	b.WriteString("**" + itoa(p.Yes) + " for** · **" + itoa(p.No) + " against**\n\n")

	if p.Detail != "" {
		b.WriteString("### The ask\n\n")
		b.WriteString("> " + escMultiline(p.Detail) + "\n\n")
	}

	if len(p.Votes) > 0 {
		b.WriteString("### Ballots\n\n")
		b.WriteString("| seat | weight | vote | reason |\n")
		b.WriteString("|---|--:|:--:|---|\n")
		for _, v := range p.Votes {
			side := "❌ against"
			if v.InFavor {
				side = "✅ for"
			}
			reason := esc(v.Reason)
			if reason == "" {
				reason = "_no reason given_"
			}
			b.WriteString("| `" + shortAddr(v.Voter) + "` | " + itoa(v.Weight) + " | " + side + " | " + reason + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("---\n\n")
	b.WriteString(renderMachinery(p))
	return b.String()
}

// renderMachinery spells out what happens next, so a reader never has to
// guess which call moves the money.
func renderMachinery(p Proposal) string {
	var b strings.Builder
	b.WriteString("### What happens next\n\n")
	switch p.Status {
	case StatusOpen:
		b.WriteString("1. Members call `Vote(id, inFavor, reason)` until block **" + itoa(p.EndsAt) + "**")
		b.WriteString(" or every seat has voted.\n")
		b.WriteString("2. Anyone calls `Finalize(" + itoa(p.ID) + ")` to close it.\n")
		b.WriteString("3. If it carries, `Execute(" + itoa(p.ID) + ")` pays the recipient.\n")
	case StatusPassed:
		b.WriteString("✅ It carried. Anyone may now call `Execute(" + itoa(p.ID) + ")` — ")
		b.WriteString("the realm pays the recipient and returns the bond.\n")
	case StatusExecuted:
		b.WriteString("💸 Paid. The bond went back to the proposer and the escrow is empty.\n")
	case StatusRejected:
		b.WriteString("❌ It failed. The bond stays in the treasury — that is the price of ")
		b.WriteString("putting a bad idea to the room.\n")
	case StatusCancelled:
		b.WriteString("↩︎ Withdrawn by the proposer before anyone voted; the bond went home.\n")
	}
	return b.String()
}

func renderMembers() string {
	var b strings.Builder

	b.WriteString("# 🪑 The seating chart\n\n")
	b.WriteString("> Delegation is liquid: hand your weight to another seat and it follows ")
	b.WriteString("their ballot. Chains resolve at vote time and cycles are refused.\n\n")

	if len(members) == 0 {
		b.WriteString("_No seats taken. `Join()` with at least " + gnot(MinStake) + "._\n")
		return b.String()
	}

	b.WriteString("| seat | stake | own weight | effective | votes cast | proposals | delegate |\n")
	b.WriteString("|---|--:|--:|--:|--:|--:|---|\n")
	for _, m := range members {
		del := "—"
		if m.Delegate != noAddr {
			del = "→ `" + shortAddr(m.Delegate) + "`"
		}
		b.WriteString("| `" + shortAddr(m.Addr) + "` | " + gnot(m.Stake) + " | " + itoa(weightOf(m.Addr)) +
			" | **" + itoa(effectiveWeight(m.Addr)) + "** | " + itoa(m.VotesCast) + " | " + itoa(m.Proposals) +
			" | " + del + " |\n")
	}
	b.WriteString("\n")

	// who actually holds power
	top, topW := noAddr, int64(0)
	for _, m := range members {
		if w := effectiveWeight(m.Addr); w > topW {
			top, topW = m.Addr, w
		}
	}
	if top != noAddr {
		b.WriteString("**Most influential seat:** `" + shortAddr(top) + "` commanding " + itoa(topW) + " vote(s).\n\n")
	}

	b.WriteString("---\n\nSeats are soulbound: `VotesCast` and `Proposals` never transfer, ")
	b.WriteString("so the record follows the member, not the wallet that happens to hold GNOT.\n")
	return b.String()
}

func renderRules() string {
	var b strings.Builder
	b.WriteString("### House rules\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| 🪑 seat | stake at least **" + gnot(MinStake) + "** |\n")
	b.WriteString("| ⚖️ weight | 1 per GNOT, hard cap **" + itoa(MaxWeight) + "** per seat |\n")
	b.WriteString("| 🔒 bond | at least **" + gnot(MinBond) + "** to open a proposal |\n")
	b.WriteString("| ⏳ window | **" + itoa(VotingBlocks) + " blocks** (~14h), or closes early when every seat voted |\n")
	b.WriteString("| 💸 payout | only `Execute()` on a passed proposal moves treasury money |\n")
	b.WriteString("| 🪶 delegation | liquid, transitive, cycle-free |\n\n")
	b.WriteString("Paths: `members` · `help` · `proposal/<id>`\n")
	return b.String()
}

func renderHelp() string {
	var b strings.Builder
	b.WriteString("# 🍺 Tavern Council — the commands\n\n")
	b.WriteString("| call | send | what it does |\n|---|---|---|\n")
	b.WriteString("| `Join()` | GNOT | take a seat, earn voting weight |\n")
	b.WriteString("| `Leave()` | — | cash the seat out; delegations to you are released |\n")
	b.WriteString("| `Donate()` | GNOT | fill the strongbox without a seat |\n")
	b.WriteString("| `DelegateTo(addr)` | — | hand your weight to another seat |\n")
	b.WriteString("| `Undelegate()` | — | take your weight back |\n")
	b.WriteString("| `Propose(title, detail, recipient, amount)` | bond | put a spend to the room |\n")
	b.WriteString("| `Vote(id, inFavor, reason)` | — | cast your ballot with a public one-liner |\n")
	b.WriteString("| `Finalize(id)` | — | close voting and record the outcome |\n")
	b.WriteString("| `Execute(id)` | — | pay a passed proposal |\n")
	b.WriteString("| `Cancel(id)` | — | pull a proposal nobody voted on yet |\n\n")
	b.WriteString("### Reads\n\n")
	b.WriteString("`GetProposal(id)` · `ProposalCount()` · `MemberCount()` · `MemberStake(addr)` · ")
	b.WriteString("`MemberWeight(addr)` · `EffectiveWeight(addr)` · `DelegateOf(addr)` · `MemberVotes(addr)` · ")
	b.WriteString("`Treasury()` · `StakedTotal()` · `DonatedTotal()` · `BondedTotal()`\n\n")
	b.WriteString("_Money only leaves through `Execute()` (a passed proposal) or `Leave()` (a member ")
	b.WriteString("cashing out their own stake). There is no admin key._\n")
	return b.String()
}

// --- drawing helpers ---------------------------------------------------

// tallyBar draws a ten-cell split bar so a glance is enough.
func tallyBar(yes, no int64) string {
	const cells = 10
	total := yes + no
	if total <= 0 {
		return "`" + strings.Repeat("▱", cells) + "` no votes yet"
	}
	filled := int((yes*cells + total/2) / total)
	if filled > cells {
		filled = cells
	}
	bar := strings.Repeat("▰", filled) + strings.Repeat("▱", cells-filled)
	return "`" + bar + "` " + itoa(yes*100/total) + "% for"
}

func statusBadge(s int) string {
	switch s {
	case StatusOpen:
		return "🟡"
	case StatusPassed:
		return "✅"
	case StatusRejected:
		return "❌"
	case StatusExecuted:
		return "💸"
	case StatusCancelled:
		return "↩︎"
	}
	return "•"
}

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

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 12 {
		return s[:6] + "…" + s[len(s)-4:]
	}
	return s
}

// esc neutralises markdown control characters in a single line so a title
// cannot inject tables, links or headings into the dashboard.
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
		"\n", " ",
	).Replace(s)
	if len(out) > 400 {
		out = out[:400] + "…"
	}
	return out
}

// escMultiline keeps line breaks but still blocks markdown injection, so
// a quoted block cannot open a table or a heading.
func escMultiline(s string) string {
	lines := strings.Split(strings.ReplaceAll(s, "\r\n", "\n"), "\n")
	for i, ln := range lines {
		lines[i] = esc(ln)
	}
	return strings.Join(lines, "\n> ")
}

func parseID(s string) (int64, bool) {
	if len(s) == 0 || len(s) > 18 {
		return 0, false
	}
	var id int64
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		id = id*10 + int64(c-'0')
	}
	if id < 1 {
		return 0, false
	}
	return id, true
}
