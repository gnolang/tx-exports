package g1ekasq5kwales2t3re9sref0l2uv32v602ec037

import (
	"strconv"
	"strings"
)

// Render is the only entry point the host calls.
func Render(path string) string {
	p := strings.TrimPrefix(path, "/")
	if p == "" {
		return renderHome()
	}
	if p == "history" {
		return renderHistory()
	}
	if strings.HasPrefix(p, "proposal/") {
		id, err := strconv.Atoi(strings.TrimPrefix(p, "proposal/"))
		if err != nil || id <= 0 {
			return renderUnavailable("Malformed proposal id.")
		}
		if pr, ok := findProposal(id); ok {
			return renderProposal(pr)
		}
		return renderUnavailable("No proposal with that id.")
	}
	return renderUnavailable("Unknown path.")
}

func renderUnavailable(why string) string {
	var b strings.Builder
	b.WriteString("# " + doc.Title + "\n\n")
	b.WriteString(why + "\n\n")
	b.WriteString("[Back to " + doc.Title + "](/r/redline)\n")
	return b.String()
}

// ---------------------------------------------------------------- home

func renderHome() string {
	var b strings.Builder
	head, ok := headRevision()
	if !ok {
		b.WriteString("# " + doc.Title + "\n\n")
		b.WriteString("No revision has been published.\n\n")
		b.WriteString("## Actions\n\n")
		b.WriteString("- Any account can publish revision 1 with `Create`.\n")
		return b.String()
	}

	b.WriteString("# " + doc.Title + "\n\n")
	verb := "Merged"
	if head.Action == "Create" {
		verb = "Created"
	}
	b.WriteString("**Current revision " + strconv.Itoa(head.Number) + "**")
	b.WriteString(" · " + verb + " by `" + head.ByAlias + "`")
	b.WriteString(" · " + ts(head.Applied) + " UTC\n\n")

	f := fence(head.Body)
	b.WriteString(f + "text\n" + head.Body + "\n" + f + "\n\n")

	b.WriteString("## Latest proposal by state\n\n")
	if len(doc.Proposals) == 0 {
		b.WriteString("No proposals yet.\n\n")
	} else {
		b.WriteString("| Proposal | Base rev | Approvals | Required | State |\n")
		b.WriteString("|:---------|---------:|----------:|---------:|:------|\n")
		for i := len(doc.Proposals) - 1; i >= 0; i-- {
			pr := doc.Proposals[i]
			b.WriteString("| [" + strconv.Itoa(pr.ID) + "](/r/redline/proposal/" + strconv.Itoa(pr.ID) + ")")
			b.WriteString(" | " + strconv.Itoa(pr.BaseRev))
			b.WriteString(" | " + strconv.Itoa(len(pr.Votes)))
			b.WriteString(" | " + strconv.Itoa(doc.Threshold))
			b.WriteString(" | " + pr.State + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Actions\n\n")
	b.WriteString("- Read [revision history](/r/redline/history).\n")
	b.WriteString("- Any account can submit a replacement for revision " + strconv.Itoa(head.Number) + " with `Propose`.\n")
	b.WriteString("- Maintainers can record one approval per open proposal with `Approve`.\n")
	b.WriteString("- A maintainer can call `Merge` on an open proposal based on the current revision with at least ")
	b.WriteString(strconv.Itoa(doc.Threshold) + " of " + strconv.Itoa(len(doc.Maintainers)) + " approvals.\n\n")
	b.WriteString("Writes require a signed transaction.\n")
	return b.String()
}

// ---------------------------------------------------------------- proposal

func renderProposal(p Proposal) string {
	head, _ := headRevision()
	base, ok := findRevision(p.BaseRev)
	if !ok {
		base = doc.Revisions[0]
	}
	d := decide(p, head)

	var b strings.Builder
	b.WriteString("# " + doc.Title + " / Proposal " + strconv.Itoa(p.ID) + "\n\n")
	b.WriteString("**" + p.State + "**")

	switch p.State {
	case StateOpen:
		b.WriteString(" · Proposed by `" + p.AuthorAlias + "` · " + ts(p.Created) + " UTC")
	case StateMerged:
		b.WriteString(" · Merged as revision " + strconv.Itoa(p.ClosedRev) + " · " + ts(p.ClosedAt) + " UTC")
		b.WriteString("\n\nProposed by `" + p.AuthorAlias + "` · " + ts(p.Created) + " UTC")
	default:
		b.WriteString(" · " + ts(p.ClosedAt) + " UTC")
		b.WriteString("\n\nProposed by `" + p.AuthorAlias + "` · " + ts(p.Created) + " UTC")
	}
	b.WriteString("\n\n")

	b.WriteString("[Back to " + doc.Title + "](/r/redline) · Base revision " + strconv.Itoa(p.BaseRev))
	b.WriteString(" · Current revision " + strconv.Itoa(head.Number) + "\n\n")

	if p.State == StateRejected {
		renderRejection(&b, p, d)
	}

	b.WriteString("## Proposed change against revision " + strconv.Itoa(p.BaseRev) + "\n\n")
	b.WriteString(diffBlock(base.Body, p.Body))

	if p.State == StateOpen {
		renderOpenDecision(&b, p, d)
	} else {
		renderClosedVotes(&b, p)
	}

	b.WriteString("\n[Revision history](/r/redline/history)\n")
	return b.String()
}

func renderRejection(b *strings.Builder, p Proposal, d Decision) {
	b.WriteString("## Rejection reason\n\n")
	switch p.Reason {
	case ReasonBaseSuperseded:
		b.WriteString("**Base revision superseded** · `" + ReasonBaseSuperseded + "`\n\n")
		if p.ClosedFrom > 0 {
			b.WriteString("[Proposal " + strconv.Itoa(p.ClosedFrom) + "](/r/redline/proposal/" +
				strconv.Itoa(p.ClosedFrom) + ") merged as revision " + strconv.Itoa(p.ClosedFromRev) + ". ")
		}
		b.WriteString("Proposal " + strconv.Itoa(p.ID) + " required revision " +
			strconv.Itoa(p.BaseRev) + " to remain current.\n\n")
	case ReasonNoApprovals:
		b.WriteString("**Approvals not reached** · `" + ReasonNoApprovals + "`\n\n")
		b.WriteString("The proposal closed with fewer approvals than required.\n\n")
	default:
		b.WriteString("Closed.\n\n")
	}
	b.WriteString("| State at closure | Actual | Required |\n")
	b.WriteString("|:-----------------------|-------:|---------:|\n")
	b.WriteString("| Current revision | " + strconv.Itoa(p.ClosedRev) + " | " + strconv.Itoa(p.BaseRev) + " |\n")
	b.WriteString("| Approvals | " + strconv.Itoa(len(p.Votes)) + " | " + strconv.Itoa(doc.Threshold) + " |\n\n")
}

func renderOpenDecision(b *strings.Builder, p Proposal, d Decision) {
	b.WriteString("\n## Approvals\n\n")
	b.WriteString("| Maintainer | Vote | Recorded (UTC) |\n")
	b.WriteString("|:-----------|:-----|:---------------|\n")
	writeVoteRows(b, p, "Pending")
	b.WriteString("\n")

	switch d.Verdict {
	case VerdictReady:
		b.WriteString("**Ready to merge** · " + strconv.Itoa(d.Approved) + " approvals recorded · " +
			strconv.Itoa(d.Required) + " required\n\n")
		b.WriteString("A maintainer can submit `Merge` if revision " + strconv.Itoa(d.BaseRev) + " is still current.\n")
	case VerdictBlocked:
		b.WriteString("**Merge blocked** · " + strconv.Itoa(d.Approved) + " approval recorded · " +
			strconv.Itoa(d.Required) + " of " + strconv.Itoa(len(doc.Maintainers)) + " required\n\n")
		b.WriteString(strconv.Itoa(d.Shortfall))
		if d.Shortfall == 1 {
			b.WriteString(" more approval is needed")
		} else {
			b.WriteString(" more approvals are needed")
		}
		if len(d.Remaining) > 0 {
			b.WriteString(" from ")
			for i, n := range d.Remaining {
				if i > 0 {
					b.WriteString(" or ")
				}
				b.WriteString("`" + n + "`")
			}
		}
		b.WriteString(". A maintainer can then submit `Merge` if revision " +
			strconv.Itoa(d.BaseRev) + " is still current.\n")
	case VerdictRejected:
		b.WriteString("**Merge not possible** · `" + d.Code + "` · current revision is " +
			strconv.Itoa(d.CurrentRev) + ", proposal targets " + strconv.Itoa(d.BaseRev) + "\n\n")
		b.WriteString("A maintainer can merge only when the base revision is current. Submit a new `Propose` against revision " +
			strconv.Itoa(d.CurrentRev) + ".\n")
	}
}

func renderClosedVotes(b *strings.Builder, p Proposal) {
	b.WriteString("\n## Votes at closure\n\n")
	b.WriteString("| Maintainer | Vote | Recorded (UTC) |\n")
	b.WriteString("|:-----------|:-----|:---------------|\n")
	writeVoteRows(b, p, "No vote")
	b.WriteString("\nProposal " + strconv.Itoa(p.ID) + " is closed.")
	if p.State == StateRejected {
		b.WriteString(" To request this change again, review the [current document](/r/redline) and submit a new `Propose` transaction.")
	}
	b.WriteString("\n")
}

func writeVoteRows(b *strings.Builder, p Proposal, missing string) {
	for _, m := range doc.Maintainers {
		found := false
		var at int64
		for _, v := range p.Votes {
			if v.Voter == m.Addr {
				found = true
				at = v.At
				break
			}
		}
		if found {
			b.WriteString("| `" + cell(m.Alias) + "` | Approved | " + ts(at) + " |\n")
		} else {
			b.WriteString("| `" + cell(m.Alias) + "` | " + missing + " | - |\n")
		}
	}
}

// ---------------------------------------------------------------- history

func renderHistory() string {
	var b strings.Builder
	head, ok := headRevision()
	b.WriteString("# " + doc.Title + " / Revision history\n\n")
	b.WriteString("[Back to " + doc.Title + "](/r/redline)")
	if ok {
		b.WriteString(" · **Current revision " + strconv.Itoa(head.Number) + "**")
	}
	b.WriteString("\n\n")

	b.WriteString("| Revision | Applied (UTC) | Action | Applied by | Proposal | Proposed by |\n")
	b.WriteString("|---------:|:--------------|:-------|:-----------|---------:|:------------|\n")
	for i := len(doc.Revisions) - 1; i >= 0; i-- {
		r := doc.Revisions[i]
		b.WriteString("| " + strconv.Itoa(r.Number))
		b.WriteString(" | " + ts(r.Applied))
		b.WriteString(" | " + r.Action)
		b.WriteString(" | `" + cell(r.ByAlias) + "`")
		if r.FromProposal > 0 {
			b.WriteString(" | [" + strconv.Itoa(r.FromProposal) + "](/r/redline/proposal/" +
				strconv.Itoa(r.FromProposal) + ")")
			b.WriteString(" | `" + cell(r.ProposedAlias) + "` |\n")
		} else {
			b.WriteString(" | - | - |\n")
		}
	}
	b.WriteString("\n[Document and proposals](/r/redline)\n")
	return b.String()
}
