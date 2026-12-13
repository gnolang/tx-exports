package bountyvault

import (
	"strconv"
	"strings"
	"time"
)

// Render draws the board for gnoweb: "" lists the newest bounties,
// "bounty/<id>" shows one, "rules" states how money moves. Text written by
// users is escaped, and submitted links are shown as text, not as links.
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "rules":
		return renderRules()
	case strings.HasPrefix(path, "bounty/"):
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "bounty/"), 10, 64)
		if err != nil || bounties.Get(key(id)) == nil {
			return "# Bounty not found\n\n[Back to the board](./bountyvault)\n"
		}
		return renderBounty(mustBounty(id))
	}
	return "# Not found\n\n[Back to the board](./bountyvault)\n"
}

func renderHome() string {
	var out strings.Builder
	out.WriteString("# BountyVault\n\n")
	out.WriteString("Rewards are paid into this realm before work starts. Unaudited hackathon build: use small amounts.\n\n")
	out.WriteString("**Held in escrow:** " + gnot(escrowed) + "  \n")
	out.WriteString("**Paid to workers:** " + gnot(paidOut) + "  \n")
	out.WriteString("**Bounties:** " + idString(lastID) + " (open: " + strconv.Itoa(countOf(StatusOpen)) + ")\n\n")

	if lastID == 0 {
		out.WriteString("No bounties yet.\n\n")
	} else {
		out.WriteString("| # | Bounty | Category | Reward | Status | Work due |\n")
		out.WriteString("|---|---|---|---|---|---|\n")
		n := 0
		bounties.ReverseIterate("", "", func(_ string, v any) bool {
			b := v.(*bounty)
			out.WriteString("| " + idString(b.id) +
				" | [" + esc(b.title) + "](./bountyvault:bounty/" + idString(b.id) + ")" +
				" | " + b.category +
				" | " + gnot(b.reward) +
				" | " + b.status +
				" | " + day(b.workDeadline) + " |\n")
			n++
			return n == 25
		})
		out.WriteString("\n")
	}
	out.WriteString("[How money moves](./bountyvault:rules)\n")
	return out.String()
}

func renderRules() string {
	return "# How money moves\n\n" +
		"- The reward is sent with `CreateBounty` and held by this realm.\n" +
		"- Accepted work: the worker receives the whole reward.\n" +
		"- Cancelled before a worker is assigned: the creator is refunded.\n" +
		"- No submission by the work deadline: the creator is refunded.\n" +
		"- No acceptance and no dispute for 48 hours after submission: the worker receives the whole reward.\n" +
		"- Dispute: the arbiter named at creation splits the reward within 48 hours.\n" +
		"- Arbiter silent for 48 hours: the worker receives half, rounded down, and the creator the rest.\n" +
		"- A deadline does not run by itself: someone calls `FinalizeExpired`, `FinalizeReview` or `FinalizeDispute`, and anyone may.\n" +
		"- There is no administrator and no fee.\n\n" +
		"The realm cannot judge the quality of work. This is a hackathon build, not audited: use small amounts.\n\n" +
		"[Back to the board](./bountyvault)\n"
}

func renderBounty(b *bounty) string {
	var out strings.Builder
	out.WriteString("# " + esc(b.title) + "\n\n")
	out.WriteString("**" + b.status + "** · " + b.category + " · bounty " + idString(b.id) + "\n\n")
	out.WriteString("| | |\n|---|---|\n")
	row(&out, "Reward", gnot(b.reward))
	row(&out, "Held in escrow", gnot(b.escrow))
	row(&out, "Creator", b.creator.String())
	row(&out, "Arbiter", b.arbiter.String())
	if b.worker != "" {
		row(&out, "Worker", b.worker.String())
	}
	row(&out, "Work due", clock(b.workDeadline))
	if b.reviewDeadline != 0 {
		row(&out, "Review ends", clock(b.reviewDeadline))
	}
	if b.disputeDeadline != 0 {
		row(&out, "Dispute ends", clock(b.disputeDeadline))
	}
	if b.closedAt != 0 {
		row(&out, "To the worker", gnot(b.workerPayout))
		row(&out, "Back to the creator", gnot(b.creatorRefund))
	}
	out.WriteString("\n## Task and acceptance criteria\n\n" + escLines(b.description) + "\n\n")
	if b.submissionRef != "" {
		out.WriteString("## Submitted\n\n" + esc(b.submissionRef) + "\n\n")
	}
	if b.disputeReason != "" {
		out.WriteString("## Dispute\n\n" + escLines(b.disputeReason) + "\n\n")
	}
	if b.resolutionReason != "" {
		out.WriteString("## Decision\n\n" + escLines(b.resolutionReason) + "\n\n")
	}
	out.WriteString("## History\n\n| When | What | By |\n|---|---|---|\n")
	for _, e := range b.activity {
		out.WriteString("| " + clock(e.at) + " | " + e.action + " → " + e.status + " | " + e.actor.String() + " |\n")
	}
	out.WriteString("\nApplications: " + strconv.Itoa(len(b.applications)) + "\n\n")
	out.WriteString("[How money moves](./bountyvault:rules) · [Back to the board](./bountyvault)\n")
	return out.String()
}

func row(out *strings.Builder, name, value string) {
	out.WriteString("| " + name + " | " + value + " |\n")
}

// gnot writes ugnot as GNOT without floating point.
func gnot(v int64) string {
	whole := strconv.FormatInt(v/1000000, 10)
	frac := v % 1000000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strconv.FormatInt(frac, 10)
	f = strings.TrimRight(strings.Repeat("0", 6-len(f))+f, "0")
	return whole + "." + f + " GNOT"
}

func clock(at int64) string {
	return time.Unix(at, 0).UTC().Format("2006-01-02 15:04 UTC")
}

func day(at int64) string {
	return time.Unix(at, 0).UTC().Format("2006-01-02")
}

// esc neutralises markdown and HTML in one line of user text.
func esc(s string) string {
	var out strings.Builder
	for _, r := range s {
		switch r {
		case '\\', '`', '*', '_', '{', '}', '[', ']', '(', ')', '<', '>', '#', '+', '-', '!', '|', '~', '=', '&':
			out.WriteByte('\\')
			out.WriteRune(r)
		case '\n', '\r', '\t':
			out.WriteByte(' ')
		default:
			out.WriteRune(r)
		}
	}
	return out.String()
}

// escLines keeps a writer's line breaks, each line escaped.
func escLines(s string) string {
	lines := strings.Split(s, "\n")
	for i, l := range lines {
		lines[i] = esc(strings.TrimSpace(l))
	}
	return strings.Join(lines, "  \n")
}
