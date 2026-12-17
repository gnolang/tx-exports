package questboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/p/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questrep/v1"
	susers "gno.land/r/sys/users"
)

const realmURL = "/r/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questboard/v1"

// Render draws the whole app as markdown, so it works in gnoweb with no frontend.
// Paths: "" (board), "status/<status>", "quest/<id>", "u/<address>",
// "leaderboard", "reviewers".
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch parts[0] {
	case "":
		return renderBoard("")
	case "status":
		if len(parts) > 1 {
			return renderBoard(parts[1])
		}
	case "quest":
		if len(parts) > 1 {
			if id, err := strconv.ParseUint(parts[1], 10, 64); err == nil {
				return renderQuest(id)
			}
		}
	case "u":
		if len(parts) > 1 {
			return renderProfile(address(parts[1]))
		}
	case "leaderboard":
		return renderLeaderboard()
	case "reviewers":
		return renderReviewers()
	}
	return "# Not found\n\n[Back to the board](" + realmURL + ")"
}

func nav() string {
	return ufmt.Sprintf("[Board](%s) · [Leaderboard](%s:leaderboard) · [Reviewers](%s:reviewers) · [Post a quest](%s$help&func=PostQuest)\n\n",
		realmURL, realmURL, realmURL, realmURL)
}

func renderBoard(filter string) string {
	var b strings.Builder
	b.WriteString("# Quest Board\n\n")
	b.WriteString("*The tavern's job board on gno.land. Money only moves when the work is accepted.*\n\n")
	b.WriteString(nav())

	open, live := 0, 0
	quests.Iterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if q.Status == StatusOpen {
			open++
		}
		if !q.Final() {
			live++
		}
		return false
	})
	b.WriteString(ufmt.Sprintf("| Open quests | In escrow | Paid to adventurers | Adventurers ranked |\n|---|---|---|---|\n| %d | %s | %s | %d |\n\n",
		open, fmtGNOT(escrowed), fmtGNOT(paidOut), countRanked()))

	filters := []string{"", StatusOpen, StatusClaimed, StatusSubmitted, StatusDisputed, StatusPaid}
	labels := []string{"All", "Open", "Claimed", "In review", "Disputed", "Paid"}
	for i, f := range filters {
		if i > 0 {
			b.WriteString(" · ")
		}
		if f == filter {
			b.WriteString("**" + labels[i] + "**")
		} else if f == "" {
			b.WriteString("[" + labels[i] + "](" + realmURL + ")")
		} else {
			b.WriteString("[" + labels[i] + "](" + realmURL + ":status/" + f + ")")
		}
	}
	b.WriteString("\n\n| # | Quest | Reward | Status | Patron | Proof | Due |\n|---|---|---|---|---|---|---|\n")
	n := 0
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		if filter != "" && q.Status != filter {
			return false
		}
		n++
		b.WriteString(ufmt.Sprintf("| %d | [%s](%s:quest/%d) | %s | %s | %s | %s | %s |\n",
			q.ID, mdEscape(q.Title), realmURL, q.ID, fmtGNOT(q.Reward), statusLabel(q.Status), name(q.Patron), q.ProofKind, due(q)))
		return n >= 100
	})
	if n == 0 {
		b.WriteString("| | No quests here yet. | | | | | |\n")
	}
	b.WriteString("\n---\nPatrons: post with `PostQuest` and send the reward. Adventurers and agents: `Claim`, then `SubmitProof`. ")
	b.WriteString("Reputation is importable by any realm via `gno.land/p/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questrep/v1`.\n")
	return b.String()
}

func renderQuest(id uint64) string {
	v := quests.Get(idKey(id))
	if v == nil {
		return "# Quest not found\n\n" + nav()
	}
	q := v.(*Quest)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# Quest #%d: %s\n\n", q.ID, mdEscape(q.Title)))
	b.WriteString(nav())
	b.WriteString(ufmt.Sprintf("| Reward | Status | Patron | Adventurer | Proof type | Due |\n|---|---|---|---|---|---|\n| **%s** | %s | %s | %s | %s | %s |\n\n",
		fmtGNOT(q.Reward), statusLabel(q.Status), name(q.Patron), nameOr(q.Adventurer, "—"), q.ProofKind, q.Deadline.UTC().Format("2006-01-02 15:04 UTC")))
	if q.Bidding {
		b.WriteString("*Bidding quest: the patron picks an adventurer from the bids.*\n\n")
	}
	b.WriteString("## Brief\n\n")
	if q.Description == "" {
		b.WriteString("*No description.*\n\n")
	} else {
		b.WriteString(q.Description + "\n\n")
	}

	if q.Proof != "" {
		b.WriteString("## Proof\n\n" + proofLink(q.ProofKind, q.Proof) + "\n\n")
	}
	if q.RejectReason != "" && q.Status != StatusPaid {
		b.WriteString("> Last rejection: " + mdEscape(q.RejectReason) + "\n\n")
	}
	if len(q.Bids) > 0 {
		b.WriteString("## Bids\n\n")
		for _, a := range q.Bids {
			st := Stats(a)
			b.WriteString(ufmt.Sprintf("- %s: score %d, %d completed, %d%% accepted · [Assign](%s$help&func=Assign&id=%d&adventurer=%s)\n",
				name(a), st.Score(), st.Completed, st.AcceptanceRate(), realmURL, q.ID, a.String()))
		}
		b.WriteString("\n")
	}
	if q.Dispute != nil {
		d := q.Dispute
		b.WriteString("## Dispute\n\n")
		for _, r := range d.Reviewers {
			vote := "waiting"
			if v, ok := d.Votes[r.String()]; ok {
				vote = "refund patron"
				if v {
					vote = "pay adventurer"
				}
			}
			b.WriteString(ufmt.Sprintf("- %s: %s\n", name(r), vote))
		}
		if d.Decided {
			if d.PayOut {
				b.WriteString("\n**Decided: adventurer paid.**\n\n")
			} else {
				b.WriteString("\n**Decided: patron refunded.**\n\n")
			}
		} else {
			b.WriteString(ufmt.Sprintf("\nReviewers vote with [Vote](%s$help&func=Vote&id=%d).\n\n", realmURL, q.ID))
		}
	}

	b.WriteString("## Actions\n\n")
	for _, a := range actionsFor(q) {
		b.WriteString(ufmt.Sprintf("- [%s](%s$help&func=%s&id=%d)\n", a, realmURL, a, q.ID))
	}
	if q.Final() {
		b.WriteString("- *This quest is closed.*\n")
	}

	b.WriteString("\n## History\n\n")
	for i := len(q.History) - 1; i >= 0; i-- {
		e := q.History[i]
		b.WriteString(ufmt.Sprintf("- `%s` %s\n", e.At.UTC().Format("Jan 02 15:04"), mdEscape(e.Text)))
	}
	return b.String()
}

func actionsFor(q *Quest) []string {
	switch q.Status {
	case StatusOpen:
		if q.LastRejected != "" {
			return []string{"Claim", "Cancel", "ExtendDeadline", "OpenDispute"}
		}
		return []string{"Claim", "Cancel", "ExtendDeadline"}
	case StatusClaimed:
		return []string{"SubmitProof", "Abandon", "Release", "ExtendDeadline"}
	case StatusSubmitted:
		return []string{"Accept", "Reject", "OpenDispute"}
	case StatusDisputed:
		return []string{"Vote"}
	}
	return nil
}

func renderProfile(a address) string {
	if !a.IsValid() {
		if u, _ := susers.ResolveName(string(a)); u != nil {
			a = u.Addr()
		} else {
			return "# Unknown adventurer\n\n" + nav()
		}
	}
	st := Stats(a)
	var b strings.Builder
	b.WriteString(ufmt.Sprintf("# %s\n\n", plainName(a)))
	b.WriteString(nav())
	b.WriteString(ufmt.Sprintf("`%s`\n\n", a.String()))
	b.WriteString(ufmt.Sprintf("| Rank | Score | Completed | Earned | Acceptance | Disputes won/lost | Posted | Paid out |\n|---|---|---|---|---|---|---|---|\n| **%s** | %d | %d | %s | %d%% | %d / %d | %d | %s |\n\n",
		questrep.Rank(st.Score()), st.Score(), st.Completed, fmtGNOT(st.Earned), st.AcceptanceRate(), st.DisputesWon, st.DisputesLost, st.Posted, fmtGNOT(st.Paid)))
	if IsReviewer(a) {
		r := reviewerOf(a)
		b.WriteString(ufmt.Sprintf("Reviewer: %d votes, %d%% with the majority.\n\n", r.Votes, r.Accuracy()))
	}
	b.WriteString("## Quests\n\n| # | Quest | Role | Reward | Status |\n|---|---|---|---|---|\n")
	n := 0
	quests.ReverseIterate("", "", func(_ string, v any) bool {
		q := v.(*Quest)
		role := ""
		if q.Patron == a {
			role = "patron"
		} else if q.Adventurer == a {
			role = "adventurer"
		}
		if role != "" {
			n++
			b.WriteString(ufmt.Sprintf("| %d | [%s](%s:quest/%d) | %s | %s | %s |\n", q.ID, mdEscape(q.Title), realmURL, q.ID, role, fmtGNOT(q.Reward), statusLabel(q.Status)))
		}
		return n >= 50
	})
	return b.String()
}

type ranked struct {
	addr address
	st   questrep.Stats
}

func leaderboard(limit int) []ranked {
	var out []ranked
	stats.Iterate("", "", func(k string, v any) bool {
		st := *(v.(*questrep.Stats))
		if st.Completed == 0 {
			return false
		}
		r := ranked{address(k), st}
		// insertion sort by score desc, then earned desc
		i := len(out)
		out = append(out, r)
		for i > 0 && better(r.st, out[i-1].st) {
			out[i] = out[i-1]
			i--
		}
		out[i] = r
		return false
	})
	if limit > 0 && len(out) > limit {
		out = out[:limit]
	}
	return out
}

func better(a, b questrep.Stats) bool {
	if a.Score() != b.Score() {
		return a.Score() > b.Score()
	}
	return a.Earned > b.Earned
}

func countRanked() int { return len(leaderboard(0)) }

func renderLeaderboard() string {
	var b strings.Builder
	b.WriteString("# Leaderboard\n\n")
	b.WriteString(nav())
	b.WriteString("Score = 10 per completed quest + 1 per GNOT earned (max 500) + acceptance rate / 10 - 5 per lost dispute. Formula: `gno.land/p/g1aq8g27wtqytpfg04gt4d93eekxst0d5atgyhjm/questrep/v1`.\n\n")
	b.WriteString("| # | Adventurer | Rank | Score | Completed | Earned | Acceptance |\n|---|---|---|---|---|---|---|\n")
	for i, r := range leaderboard(50) {
		b.WriteString(ufmt.Sprintf("| %d | %s | %s | %d | %d | %s | %d%% |\n",
			i+1, name(r.addr), questrep.Rank(r.st.Score()), r.st.Score(), r.st.Completed, fmtGNOT(r.st.Earned), r.st.AcceptanceRate()))
	}
	return b.String()
}

func renderReviewers() string {
	var b strings.Builder
	b.WriteString("# Reviewers\n\n")
	b.WriteString(nav())
	b.WriteString(ufmt.Sprintf("Three active reviewers are drawn for each dispute; parties to the quest are skipped. Anyone with a quest score of %d can join with [ApplyAsReviewer](%s$help&func=ApplyAsReviewer).\n\n", ReviewerMinScore, realmURL))
	b.WriteString("| Reviewer | Active | Votes | With majority |\n|---|---|---|---|\n")
	for _, a := range revOrder {
		r := reviewerOf(a)
		active := "no"
		if r.Active {
			active = "yes"
		}
		b.WriteString(ufmt.Sprintf("| %s | %s | %d | %d%% |\n", name(a), active, r.Votes, r.Accuracy()))
	}
	return b.String()
}

// ---------------------------------------------------------------- helpers

// name links to the profile, showing the registered gno.land username when there is one.
func name(a address) string {
	return ufmt.Sprintf("[%s](%s:u/%s)", plainName(a), realmURL, a.String())
}

func nameOr(a address, empty string) string {
	if a == "" {
		return empty
	}
	return name(a)
}

func plainName(a address) string {
	if u := susers.ResolveAddress(a); u != nil {
		return "@" + u.Name()
	}
	return short(a)
}

func short(a address) string {
	s := a.String()
	if len(s) < 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func proofLink(kind, proof string) string {
	if kind == ProofPackage || strings.HasPrefix(proof, "gno.land/") {
		p := strings.TrimPrefix(proof, "gno.land")
		return ufmt.Sprintf("Deployed package: [%s](%s) · [read the source](%s$source)", proof, p, p)
	}
	if strings.HasPrefix(proof, "https://") {
		return ufmt.Sprintf("[%s](%s)", proof, proof)
	}
	return "`" + proof + "`"
}

func statusLabel(s string) string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusClaimed:
		return "Claimed"
	case StatusSubmitted:
		return "In review"
	case StatusDisputed:
		return "Disputed"
	case StatusPaid:
		return "Paid"
	case StatusRefunded:
		return "Refunded"
	case StatusCancelled:
		return "Cancelled"
	}
	return s
}

func due(q *Quest) string {
	if q.Final() {
		return "—"
	}
	left := q.Deadline.Sub(time.Now())
	if left <= 0 {
		return "overdue"
	}
	h := int64(left / time.Hour)
	if h >= 48 {
		return ufmt.Sprintf("%dd", h/24)
	}
	if h >= 1 {
		return ufmt.Sprintf("%dh", h)
	}
	return ufmt.Sprintf("%dm", int64(left/time.Minute))
}

func fmtGNOT(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return ufmt.Sprintf("%d GNOT", whole)
	}
	fs := strconv.FormatInt(frac+1_000_000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return ufmt.Sprintf("%d.%s GNOT", whole, fs)
}

func mdEscape(s string) string {
	r := strings.NewReplacer("|", "\\|", "\n", " ", "[", "\\[", "]", "\\]", "<", "&lt;", ">", "&gt;")
	return r.Replace(s)
}
