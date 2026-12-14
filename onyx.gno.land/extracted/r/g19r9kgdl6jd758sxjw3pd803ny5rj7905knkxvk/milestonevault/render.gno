package milestonevault

import (
	"strconv"
	"strings"
	"time"
)

// Render is the product surface: gnoweb renders this Markdown, so the vault
// needs no separate frontend or backend. Paths:
//
//	""              dashboard: totals, grants, reputation leaderboard, how-to
//	"grant/<id>"    one grant with milestones, evidence, and every vote
//	"who/<g1addr>"  one address's reputation record and grants
func Render(path string) string {
	if strings.HasPrefix(path, "grant/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "grant/"))
		if err != nil {
			return "# MilestoneVault\n\nUnknown grant path.\n"
		}
		for _, g := range grants {
			if g.ID == id {
				return renderGrant(g)
			}
		}
		return "# MilestoneVault\n\nGrant " + strconv.Itoa(id) + " does not exist yet.\n"
	}
	if strings.HasPrefix(path, "who/") {
		return renderWho(address(strings.TrimPrefix(path, "who/")))
	}
	return renderHome()
}

func renderHome() string {
	lockedNow, paid, back := Totals()
	var b strings.Builder
	b.WriteString("# 🏦 MilestoneVault\n\n")
	b.WriteString("**Milestone grant escrow with independent reviewer quorum, scored partial settlement, a dispute window, and on-chain reputation.** ")
	b.WriteString("Sponsors lock the full grant up front; builders get paid tranche by tranche as reviewers score real evidence; nobody has to trust anybody's say-so.\n\n")
	b.WriteString("| Escrow locked now | Paid to builders | Refunded to sponsors | Grants |\n")
	b.WriteString("| --- | --- | --- | --- |\n")
	b.WriteString("| " + gnot(lockedNow) + " | " + gnot(paid) + " | " + gnot(back) +
		" | " + strconv.Itoa(len(grants)) + " |\n\n")
	b.WriteString("Escrow audit: state-derived locked total is **" + gnot(EscrowLocked()) +
		"** — compare it with this realm's balance in the header above. They must match up to any stray coins sent directly to the realm address.\n\n")

	b.WriteString("## Grants\n\n")
	if len(grants) == 0 {
		b.WriteString("_No grants yet. Create the first one from the Actions tab: `CreateGrant` with the milestone amounts attached as ugnot._\n\n")
	}
	// Newest first, capped so the page stays readable.
	shown := 0
	for i := len(grants) - 1; i >= 0 && shown < 25; i-- {
		g := grants[i]
		shown++
		b.WriteString("### Grant #" + strconv.Itoa(g.ID) + " — " + esc(g.Title) + "\n\n")
		b.WriteString("- Sponsor `" + string(g.Sponsor) + "` → builder `" + string(g.Builder) + "`\n")
		b.WriteString("- Reviewers: " + strconv.Itoa(len(g.Reviewers)) +
			", quorum " + strconv.Itoa(g.Quorum) +
			", dispute window " + strconv.FormatInt(g.DisputeHours, 10) + "h" +
			", deadline " + unixDate(g.Deadline) + grantFlags(g) + "\n")
		b.WriteString("- Progress: " + progressBar(g) + " " + progressText(g) + "\n")
		b.WriteString("- Detail: open `grant/" + strconv.Itoa(g.ID) + "` on this realm\n\n")
	}

	b.WriteString("## Builder reputation\n\n")
	leaders := leaderboard()
	if len(leaders) == 0 {
		b.WriteString("_No settled milestones yet, so nobody is rated. Reputation here is earned from scored deliveries, never bought or self-declared._\n\n")
	} else {
		b.WriteString("| Builder | Score | Earned | Released | Refunded |\n| --- | --- | --- | --- | --- |\n")
		for _, s := range leaders {
			b.WriteString("| `" + string(s.Addr) + "` | " + strconv.Itoa(builderScore(s)) +
				"/100 | " + gnot(s.Earned) + " | " + strconv.Itoa(s.MilestonesReleased) +
				" | " + strconv.Itoa(s.MilestonesRefunded) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## How it works\n\n")
	b.WriteString("1. **Sponsor** calls `CreateGrant(builder, title, description, reviewersCSV, quorum, disputeHours, deadlineHours, \"Title:amount;...\")` and attaches the milestone total in ugnot. Reviewers must be independent of both parties.\n")
	b.WriteString("2. **Builder** calls `SubmitDeliverable(grantID, milestoneIdx, evidenceURL, sha256hex)` — the hash pins exactly what reviewers will score.\n")
	b.WriteString("3. **Reviewers** call `Vote(grantID, milestoneIdx, approve, score, note)`. Quorum approval settles at the mean score: 80% done pays 80%, refunds 20%.\n")
	b.WriteString("4. Either party may `Dispute(...)` inside the window, sending the tranche to a final reviewer vote. Otherwise anyone calls `Release(...)` after the window.\n")
	b.WriteString("5. Rejected work can be resubmitted up to 3 attempts; after that, or past the deadline, or on sponsor cancel of untouched tranches, the money returns automatically.\n\n")
	b.WriteString("_Built for the Gnome Tavern Hackathon on Gno.land (Onyx testnet). Every rule above is enforced by this realm's code — read it in the Source tab._\n")
	return b.String()
}

func renderGrant(g *Grant) string {
	var b strings.Builder
	b.WriteString("# Grant #" + strconv.Itoa(g.ID) + " — " + esc(g.Title) + "\n\n")
	if g.Description != "" {
		b.WriteString(esc(g.Description) + "\n\n")
	}
	b.WriteString("- Sponsor: `" + string(g.Sponsor) + "`\n")
	b.WriteString("- Builder: `" + string(g.Builder) + "`\n")
	b.WriteString("- Reviewers (" + strconv.Itoa(g.Quorum) + " of " +
		strconv.Itoa(len(g.Reviewers)) + " to approve):")
	for _, r := range g.Reviewers {
		b.WriteString(" `" + string(r) + "`")
	}
	b.WriteString("\n- Created " + unixDate(g.CreatedAt) + ", deadline " +
		unixDate(g.Deadline) + ", dispute window " +
		strconv.FormatInt(g.DisputeHours, 10) + "h" + grantFlags(g) + "\n")
	b.WriteString("- Progress: " + progressBar(g) + " " + progressText(g) + "\n\n")

	for i, m := range g.Milestones {
		b.WriteString("## Milestone " + strconv.Itoa(i) + " — " + esc(m.Title) +
			" · " + gnot(m.Amount) + " · " + stateBadge(m.State) + "\n\n")
		if m.EvidenceURL != "" {
			b.WriteString("- Evidence: " + esc(m.EvidenceURL) + "\n")
			b.WriteString("- Evidence sha256: `" + m.EvidenceHash + "`\n")
			b.WriteString("- Attempts: " + strconv.Itoa(m.Attempts) + "/" +
				strconv.Itoa(MaxAttempts) + ", submitted " + unixDate(m.SubmittedAt) + "\n")
		}
		if m.State == StateSettling {
			b.WriteString("- Approved at mean score **" + strconv.Itoa(m.AvgScore) +
				"/100**. Dispute window closes " + unixDate(m.DisputeUntil) +
				"; after that anyone can call `Release(" + strconv.Itoa(g.ID) +
				", " + strconv.Itoa(i) + ")`.\n")
		}
		if m.State == StateDisputed {
			b.WriteString("- ⚖️ Disputed by `" + string(m.DisputedBy) + "`: " +
				esc(m.DisputeReason) + " — final reviewer vote in progress.\n")
		}
		if m.State == StateReleased {
			b.WriteString("- Settled " + unixDate(m.SettledAt) + " at score " +
				strconv.Itoa(m.AvgScore) + "/100: builder received **" +
				gnot(m.PaidBuilder) + "**, sponsor refunded " + gnot(m.PaidSponsor) + ".\n")
		}
		if m.State == StateRefunded {
			b.WriteString("- Refunded to sponsor: **" + gnot(m.PaidSponsor) +
				"** on " + unixDate(m.SettledAt) + ".\n")
		}
		if len(m.Votes) > 0 {
			b.WriteString("\n| Round | Reviewer | Vote | Score | Note |\n| --- | --- | --- | --- | --- |\n")
			for _, v := range m.Votes {
				verdict := "❌ reject"
				if v.Approve {
					verdict = "✅ approve"
				}
				b.WriteString("| " + strconv.Itoa(v.Round) + " | `" + string(v.Reviewer) +
					"` | " + verdict + " | " + strconv.Itoa(v.Score) + " | " +
					esc(v.Note) + " |\n")
			}
		}
		b.WriteString("\n")
	}
	return b.String()
}

func renderWho(addr address) string {
	line, _ := Reputation(addr)
	var b strings.Builder
	b.WriteString("# Reputation\n\n" + esc(line) + "\n\n")
	b.WriteString("## Grants involving this address\n\n")
	found := false
	for _, g := range grants {
		if g.Sponsor == addr || g.Builder == addr || isReviewer(g, addr) {
			found = true
			role := "reviewer"
			if g.Sponsor == addr {
				role = "sponsor"
			} else if g.Builder == addr {
				role = "builder"
			}
			b.WriteString("- Grant #" + strconv.Itoa(g.ID) + " (" + role + ") — " +
				esc(g.Title) + " · " + progressText(g) + "\n")
		}
	}
	if !found {
		b.WriteString("_None yet._\n")
	}
	return b.String()
}

// leaderboard returns rated builders, best score first (insertion sort; the
// stats list is small and Render must stay cheap and deterministic).
func leaderboard() []*Stats {
	var rated []*Stats
	for _, s := range stats {
		if s.ScoreCount > 0 {
			rated = append(rated, s)
		}
	}
	for i := 1; i < len(rated); i++ {
		for j := i; j > 0 && builderScore(rated[j]) > builderScore(rated[j-1]); j-- {
			rated[j], rated[j-1] = rated[j-1], rated[j]
		}
	}
	if len(rated) > 10 {
		rated = rated[:10]
	}
	return rated
}

func progressBar(g *Grant) string {
	done, total := 0, len(g.Milestones)
	for _, m := range g.Milestones {
		if m.State == StateReleased || m.State == StateRefunded {
			done++
		}
	}
	bar := ""
	for i := 0; i < total; i++ {
		if i < done {
			bar += "█"
		} else {
			bar += "░"
		}
	}
	return bar
}

func progressText(g *Grant) string {
	var lockedAmt, paidAmt int64
	settled := 0
	for _, m := range g.Milestones {
		switch m.State {
		case StateReleased, StateRefunded:
			settled++
			paidAmt += m.PaidBuilder
		default:
			lockedAmt += m.Amount
		}
	}
	return strconv.Itoa(settled) + "/" + strconv.Itoa(len(g.Milestones)) +
		" milestones settled, " + gnot(lockedAmt) + " still locked, " +
		gnot(paidAmt) + " paid to builder"
}

func grantFlags(g *Grant) string {
	if g.Cancelled {
		return " · 🚫 cancelled (open tranches refunded)"
	}
	if time.Now().Unix() > g.Deadline {
		return " · ⏰ past deadline"
	}
	return ""
}

func stateBadge(state string) string {
	switch state {
	case StateOpen:
		return "🟡 open"
	case StateInReview:
		return "🔎 in review"
	case StateSettling:
		return "⏳ settling (dispute window)"
	case StateDisputed:
		return "⚖️ disputed"
	case StateReleased:
		return "✅ released"
	case StateRefunded:
		return "↩️ refunded"
	}
	return state
}

func unixDate(ts int64) string {
	if ts == 0 {
		return "—"
	}
	return time.Unix(ts, 0).UTC().Format("2006-01-02 15:04 UTC")
}

// esc neutralizes user text before it lands in Render Markdown, so a grant
// title cannot break tables or inject links/formatting into the page.
func esc(s string) string {
	r := strings.NewReplacer(
		"\n", " ", "\r", " ", "|", "\\|", "`", "'",
		"[", "(", "]", ")", "<", "(", ">", ")",
	)
	return r.Replace(s)
}
