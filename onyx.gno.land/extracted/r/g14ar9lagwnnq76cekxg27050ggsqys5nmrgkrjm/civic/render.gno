package civic

import (
	"strings"
)

// Render draws the civic hall.
//
//	""              dashboard: constitution, tiers, board
//	"constitution"  the articles in full
//	"registry"      public register of seats and laws
//	"proposal/N"    one proposal with its ballots
func Render(path string) string {
	path = strings.Trim(path, "/")
	switch {
	case path == "":
		return renderDashboard()
	case path == "constitution":
		return renderConstitution()
	case path == "registry":
		return renderRegistry()
	case strings.HasPrefix(path, "proposal/"):
		id, ok := parseID(strings.TrimPrefix(path, "proposal/"))
		if !ok {
			return "# ⚖️ Civic Hall\n\n> No such proposal.\n"
		}
		return renderProposal(id)
	}
	return "# ⚖️ Civic Hall\n\n> Unknown page: `" + esc(path) + "`\n"
}

func renderDashboard() string {
	var b strings.Builder

	b.WriteString("# ⚖️ Civic Hall\n\n")
	b.WriteString("> **Power comes from your tier, not your balance.** ")
	b.WriteString("A citizen, a steward and a founder each hold one seat and carry 1, 3 or 9 votes — ")
	b.WriteString("paying in more GNOT does not buy more say. Ordinary laws pass on a simple majority; ")
	b.WriteString("the constitution only moves on a supermajority with a founder behind it.\n\n")

	b.WriteString("### The room\n\n")
	b.WriteString("| 👥 seats | ⚡ total power | 💰 treasury | 🎁 donated | 📜 laws | 📝 amendments |\n")
	b.WriteString("|--:|--:|--:|--:|--:|--:|\n")
	b.WriteString("| **" + itoa(int64(len(members))) + "** | **" + itoa(totalPower()) + "** | " +
		gnot(treasury) + " | " + gnot(donated) + " | " + itoa(enactedLaws) + " | " + itoa(amendments) + " |\n\n")

	// tier ladder with power, deliberately showing that stake != power
	b.WriteString("### The tiers\n\n")
	b.WriteString("| tier | seats | votes each | stake to sit |\n")
	b.WriteString("|---|--:|--:|--:|\n")
	b.WriteString(tierRow("🟢 citizen", TierCitizen, PowerCitizen, StakeCitizen))
	b.WriteString(tierRow("🔵 steward", TierSteward, PowerSteward, StakeSteward))
	b.WriteString(tierRow("🟣 founder", TierFounder, PowerFounder, StakeFounder))
	b.WriteString("\n_A founder holding 5× the stake of a citizen carries 9 votes, not 5× the votes._\n")
	b.WriteString("_Stake is a refundable deposit against the tier; it never converts into weight._\n\n")

	b.WriteString(renderConstitutionBlock())

	if len(proposals) == 0 {
		b.WriteString("### The board\n\n")
		b.WriteString("_Nothing on the board. Seated members can open a law with `ProposeLaw()`, ")
		b.WriteString("a payment with `ProposeSpend()`, or change an article with `ProposeAmendment()`._\n\n")
		b.WriteString("Paths: `constitution` · `registry` · `proposal/<id>`\n")
		return b.String()
	}

	b.WriteString("### The board\n\n")
	for i := len(proposals) - 1; i >= 0; i-- {
		p := proposals[i]
		b.WriteString("#### " + badge(p.Status) + " #" + itoa(p.ID) + " · " + kindLabel(p.Kind) + " — " + esc(p.Title) + "\n\n")
		b.WriteString(tallyBar(*p) + "\n\n")
		if p.Amount > 0 {
			b.WriteString("pays **" + gnot(p.Amount) + "** to `" + shortAddr(p.Recipient) + "`\n\n")
		}
		if p.Kind == KindAmend {
			b.WriteString("amends article **" + esc(p.Article) + "**\n\n")
		}
	}

	b.WriteString("---\n\nPaths: `constitution` · `registry` · `proposal/<id>`\n")
	return b.String()
}

func tierRow(label string, tier, power int, stake int64) string {
	return "| " + label + " | " + itoa(TierCount(tier)) + " | **" + itoa(int64(power)) + "** | " +
		gnot(stake) + " |\n"
}

func renderConstitutionBlock() string {
	var b strings.Builder
	b.WriteString("### Constitution\n\n")
	b.WriteString("| article | in force |\n|---|---|\n")
	b.WriteString("| **" + ArtTierPower + "** — voting power comes from tier, never from stake or balance | ✅ |\n")
	b.WriteString("| **" + ArtNoSpendNoLaw + "** — treasury money only moves under an enacted law | ✅ |\n")
	b.WriteString("| **" + ArtOneSeat + "** — one address holds one seat | ✅ |\n\n")
	b.WriteString("Changing an article needs **" + pctString(SuperMajority) + "** of the weight cast ")
	b.WriteString("**and** at least " + itoa(FounderQuorum) + " founder in favour.\n\n")
	return b.String()
}

func renderConstitution() string {
	var b strings.Builder
	b.WriteString("# 📜 The Constitution\n\n")
	b.WriteString("> These articles bind every law. A proposal that breaches one is refused ")
	b.WriteString("before it ever reaches the ballot — the check runs inside `Propose*`, not after the vote.\n\n")

	b.WriteString("## " + ArtTierPower + "\n\n")
	b.WriteString("Voting power is a property of the seat's tier: citizen 1, steward 3, founder 9. ")
	b.WriteString("Stake is a refundable deposit that qualifies a seat for a tier and is returned on ")
	b.WriteString("`Leave()`. No balance, however large, produces extra weight. ")
	b.WriteString("A law whose text asserts `weight = stake` or `one vote per GNOT` is unconstitutional ")
	b.WriteString("and is rejected at proposal time.\n\n")

	b.WriteString("## " + ArtNoSpendNoLaw + "\n\n")
	b.WriteString("Treasury money leaves the realm only through `Enact()` on a proposal that passed ")
	b.WriteString("as a law and was recorded in the law book. There is no admin key and no direct ")
	b.WriteString("withdrawal path.\n\n")

	b.WriteString("## " + ArtOneSeat + "\n\n")
	b.WriteString("One address holds one seat. A seat's tier can never be raised by sending more ")
	b.WriteString("money to an existing seat: `Join()` refuses an address that is already seated. ")
	b.WriteString("Changing tier requires `Leave()` and re-joining, which forfeits seniority.\n\n")

	b.WriteString("---\n\n")
	b.WriteString("### Amendment threshold\n\n")
	b.WriteString("| requirement | value |\n|---|---|\n")
	b.WriteString("| share of weight cast | **" + pctString(SuperMajority) + "** |\n")
	b.WriteString("| founders in favour | **" + itoa(FounderQuorum) + "** |\n")
	b.WriteString("| turnout floor | **" + itoa(MinTurnoutPct) + "%** of total power |\n\n")
	b.WriteString("Back to the hall: clear the path.\n")
	return b.String()
}

func renderRegistry() string {
	var b strings.Builder

	b.WriteString("# 🗂️ Public Registry\n\n")
	b.WriteString("> Everything the room needs to judge a candidate, a delegate or a law, ")
	b.WriteString("read straight off the chain.\n\n")

	b.WriteString("## Seats\n\n")
	if len(members) == 0 {
		b.WriteString("_No seats taken._\n\n")
	} else {
		b.WriteString("| seat | tier | votes | stake | joined at block | ballots cast |\n")
		b.WriteString("|---|---|--:|--:|--:|--:|\n")
		for _, m := range members {
			b.WriteString("| `" + shortAddr(m.Addr) + "` | " + tierLabel(m.Tier) + " | **" + itoa(powerOf(m.Tier)) +
				"** | " + gnot(m.Stake) + " | " + itoa(m.JoinedAt) + " | " + itoa(m.VotesCast) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Law book\n\n")
	if len(lawBook) == 0 {
		b.WriteString("_No laws enacted yet._\n\n")
	} else {
		b.WriteString("| id | title | kind | outcome |\n")
		b.WriteString("|--:|---|---|---|\n")
		for _, id := range lawBook {
			if id < 1 || id > int64(len(proposals)) {
				continue
			}
			p := proposals[id-1]
			b.WriteString("| " + itoa(p.ID) + " | " + esc(p.Title) + " | " + kindLabel(p.Kind) +
				" | " + badge(p.Status) + " " + statusWord(p.Status) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("---\n\nBack to the hall: clear the path.\n")
	return b.String()
}

func renderProposal(id int64) string {
	p, ok := GetProposal(id)
	if !ok {
		return "# ⚖️ Civic Hall\n\n> No such proposal.\n"
	}

	var b strings.Builder
	b.WriteString("# " + badge(p.Status) + " " + kindLabel(p.Kind) + " #" + itoa(p.ID) + "\n\n")
	b.WriteString("## " + esc(p.Title) + "\n\n")

	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| kind | " + kindLabel(p.Kind) + " |\n")
	b.WriteString("| proposer | `" + shortAddr(p.Proposer) + "` |\n")
	if p.Amount > 0 {
		b.WriteString("| pays | **" + gnot(p.Amount) + "** to `" + shortAddr(p.Recipient) + "` |\n")
	}
	if p.Kind == KindAmend {
		b.WriteString("| amends | **" + esc(p.Article) + "** |\n")
	}
	b.WriteString("| opened at block | " + itoa(p.OpenedAt) + " |\n")
	b.WriteString("| closes at block | " + itoa(p.EndsAt) + " |\n")
	b.WriteString("| ballots | " + itoa(p.Voters) + " of " + itoa(int64(len(members))) + " seat(s) |\n\n")

	b.WriteString("### Tally\n\n")
	b.WriteString(tallyBar(p) + "\n\n")

	if p.Kind == KindAmend {
		b.WriteString("Needs **" + pctString(SuperMajority) + "** of the weight cast and a founder in favour. ")
		b.WriteString("Founders in favour so far: **" + itoa(p.Founders) + "**.\n\n")
	} else {
		b.WriteString("Needs a simple majority of the weight cast, with turnout of at least ")
		b.WriteString(itoa(MinTurnoutPct) + "% of total power.\n\n")
	}

	if p.Body != "" {
		b.WriteString("### The text\n\n")
		b.WriteString("> " + escMultiline(p.Body) + "\n\n")
	}

	if len(p.Votes) > 0 {
		b.WriteString("### Ballots\n\n")
		b.WriteString("| seat | tier | votes | ballot | reason |\n")
		b.WriteString("|---|--:|--:|:--:|---|\n")
		for _, v := range p.Votes {
			side := "❌ no"
			if v.InFavor {
				side = "✅ yes"
			}
			reason := esc(v.Reason)
			if reason == "" {
				reason = "_no reason given_"
			}
			b.WriteString("| `" + shortAddr(v.Voter) + "` | " + tierLabel(v.Tier) + " | " + itoa(v.Weight) +
				" | " + side + " | " + reason + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("---\n\n")
	b.WriteString("### What happens next\n\n")
	switch p.Status {
	case StatusOpen:
		b.WriteString("1. Seated members call `Vote(id, inFavor, reason)` until block " + itoa(p.EndsAt) + ".\n")
		b.WriteString("2. Anyone calls `Finalize(" + itoa(p.ID) + ")` to close it.\n")
		b.WriteString("3. If it carries, `Enact(" + itoa(p.ID) + ")` writes it into the law book")
		if p.Amount > 0 {
			b.WriteString(" and pays the recipient")
		}
		b.WriteString(".\n")
	case StatusPassed:
		b.WriteString("✅ Carried. Anyone may call `Enact(" + itoa(p.ID) + ")` to put it in force.\n")
	case StatusExecuted:
		b.WriteString("📜 In force. Recorded in the law book; it cannot be undone by a later proposal ")
		b.WriteString("without going through another vote.\n")
	case StatusRejected:
		b.WriteString("❌ Failed. It did not clear the threshold for its kind.\n")
	case StatusCancelled:
		b.WriteString("↩︎ Withdrawn by its proposer before any ballot.\n")
	}
	return b.String()
}

// --- drawing -----------------------------------------------------------

func tallyBar(p Proposal) string {
	const cells = 10
	cast := p.Yes + p.No
	total := totalPower()
	if cast <= 0 {
		return "`" + strings.Repeat("▱", cells) + "` no ballots yet"
	}
	filled := int((p.Yes*cells + cast/2) / cast)
	if filled > cells {
		filled = cells
	}
	bar := strings.Repeat("▰", filled) + strings.Repeat("▱", cells-filled)
	turnout := int64(0)
	if total > 0 {
		turnout = cast * 100 / total
	}
	return "`" + bar + "` **" + itoa(p.Yes) + "** yes · **" + itoa(p.No) + "** no · turnout " + itoa(turnout) + "%"
}

func kindLabel(k int) string {
	if k == KindAmend {
		return "amendment"
	}
	return "law"
}

func tierLabel(t int) string {
	switch t {
	case TierCitizen:
		return "🟢 citizen"
	case TierSteward:
		return "🔵 steward"
	case TierFounder:
		return "🟣 founder"
	}
	return "—"
}

func badge(s int) string {
	switch s {
	case StatusOpen:
		return "🟡"
	case StatusPassed:
		return "✅"
	case StatusExecuted:
		return "📜"
	case StatusRejected:
		return "❌"
	case StatusCancelled:
		return "↩︎"
	}
	return "•"
}

func statusWord(s int) string {
	switch s {
	case StatusOpen:
		return "voting"
	case StatusPassed:
		return "passed"
	case StatusExecuted:
		return "in force"
	case StatusRejected:
		return "rejected"
	case StatusCancelled:
		return "withdrawn"
	}
	return "?"
}

func pctString(perMille int) string {
	return itoa(int64(perMille/10)) + "." + itoa(int64(perMille%10)) + "%"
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

func esc(s string) string {
	out := strings.NewReplacer(
		"\\", "\\\\", "|", "\\|", "[", "\\[", "]", "\\]",
		"*", "\\*", "_", "\\_", "`", "\\`",
		"<", "&lt;", ">", "&gt;", "\r", " ", "\n", " ",
	).Replace(s)
	if len(out) > 400 {
		out = out[:400] + "…"
	}
	return out
}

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
