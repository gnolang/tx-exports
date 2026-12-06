package agentbountyboard

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1lmulq7yuakfqq6p9xfd7q9ej3pzhpy3mzzst9y/bountylogic"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/ufmt/v0"
)

// Render serves the board's gnoweb pages:
//
//	""              board home: stats + active bounties + recent settlements
//	"bounty/<id>"   bounty detail with state-appropriate action links
//	"profile/<addr>" reputation page for an address
//
// All user-supplied text is sanitized before it reaches markdown.
func Render(path string) string {
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "bounty/") {
		idStr := strings.TrimPrefix(path, "bounty/")
		id, err := strconv.Atoi(idStr)
		if err != nil || id <= 0 {
			return "# 404\n\nUnknown bounty.\n"
		}
		b := getBounty(id)
		if b == nil {
			return "# 404\n\nUnknown bounty.\n"
		}
		return renderBounty(b)
	}
	if strings.HasPrefix(path, "profile/") {
		addrStr := strings.TrimPrefix(path, "profile/")
		if !looksLikeAddress(addrStr) {
			return "# 404\n\nUnknown address.\n"
		}
		return renderProfile(address(addrStr))
	}
	return "# 404\n\nUnknown page. [Back to the board](" + RealmLink + ")\n"
}

func renderHome() string {
	now := time.Now().Unix()
	var sb strings.Builder

	sb.WriteString("# Agent Bounty Board\n\n")
	sb.WriteString("Escrowed tasks for agents and humans. Post a bounty, claim work, get paid on approval — ")
	sb.WriteString("or automatically, if the poster goes silent after on-time delivery.\n\n")
	sb.WriteString(ufmt.Sprintf("- **%d** bounties posted · **%s** currently in escrow · **%s** paid out · **%s** refunded\n",
		nextID,
		bountylogic.FormatGNOT(escrowHeld),
		bountylogic.FormatGNOT(totalPaidOut),
		bountylogic.FormatGNOT(totalRefunded)))
	sb.WriteString(ufmt.Sprintf("- [Post a bounty](%s$help&func=PostBounty)\n\n", RealmLink))

	active := collectBounties(func(b *bountylogic.Bounty) bool { return b.Status.IsActive() })
	sb.WriteString("## Active bounties\n\n")
	if len(active) == 0 {
		sb.WriteString("No active bounties yet. Post the first one.\n")
	}
	for _, b := range active {
		sb.WriteString(bountyLine(b, now))
	}

	settled := collectBounties(func(b *bountylogic.Bounty) bool { return b.Status.IsFinal() })
	if len(settled) > 0 {
		sb.WriteString("\n## Recently settled\n\n")
		shown := 0
		for _, b := range settled {
			if shown >= 5 {
				break
			}
			sb.WriteString(bountyLine(b, now))
			shown++
		}
	}

	sb.WriteString("\n---\n\n")
	sb.WriteString("How it works: the poster escrows the reward when posting. A worker claims, submits proof before the deadline, ")
	sb.WriteString("and the poster approves to release payment. Rejection is only possible before the deadline; ")
	sb.WriteString("work submitted on time that the poster leaves unreviewed for 7 days past the deadline is paid automatically. ")
	sb.WriteString("Unclaimed or undelivered bounties refund to the poster after the deadline.\n")
	return sb.String()
}

func renderBounty(b *bountylogic.Bounty) string {
	now := time.Now().Unix()
	var sb strings.Builder

	sb.WriteString(ufmt.Sprintf("# #%d %s\n\n", b.ID, sanitize.InlineText(b.Title)))
	sb.WriteString(ufmt.Sprintf("- **Status:** %s\n", b.Status.String()))
	sb.WriteString(ufmt.Sprintf("- **Reward:** %s\n", bountylogic.FormatGNOT(b.Reward)))
	sb.WriteString(ufmt.Sprintf("- **Poster:** [%s](%s:profile/%s)\n", shortAddr(b.Poster), RealmLink, b.Poster.String()))
	if b.Claimer != "" {
		sb.WriteString(ufmt.Sprintf("- **Claimer:** [%s](%s:profile/%s)\n", shortAddr(b.Claimer), RealmLink, b.Claimer.String()))
	}
	sb.WriteString(ufmt.Sprintf("- **Deadline:** %s (%s)\n",
		bountylogic.FormatDeadline(b.Deadline), bountylogic.Remaining(b.Deadline, now)))
	if b.Status == bountylogic.StatusSubmitted {
		sb.WriteString(ufmt.Sprintf("- **Review window closes:** %s — unreviewed work auto-pays after this\n",
			bountylogic.FormatDeadline(b.Deadline+bountylogic.ReviewWindowSeconds)))
	}
	sb.WriteString(ufmt.Sprintf("- **Submissions:** %d\n", b.Submissions))

	if b.Description != "" {
		sb.WriteString("\n## Task\n\n")
		sb.WriteString(sanitize.Block(b.Description))
		sb.WriteString("\n")
	}
	if b.ProofURI != "" {
		sb.WriteString("\n## Submitted proof\n\n")
		sb.WriteString(sanitize.InlineText(b.ProofURI))
		sb.WriteString("\n")
	}

	sb.WriteString("\n## Actions\n\n")
	switch b.Status {
	case bountylogic.StatusOpen:
		sb.WriteString(actionLink("Claim this bounty", "ClaimBounty", b.ID))
		sb.WriteString(actionLink("Cancel (poster only)", "CancelBounty", b.ID))
		sb.WriteString(actionLink("Expire & refund (after deadline)", "ExpireBounty", b.ID))
	case bountylogic.StatusClaimed:
		sb.WriteString(actionLink("Submit work", "SubmitWork", b.ID))
		sb.WriteString(actionLink("Expire & refund (after deadline)", "ExpireBounty", b.ID))
	case bountylogic.StatusSubmitted:
		sb.WriteString(actionLink("Approve & pay (poster only)", "ApproveWork", b.ID))
		sb.WriteString(actionLink("Reject (poster only, before deadline)", "RejectWork", b.ID))
		sb.WriteString(actionLink("Settle after review window", "ExpireBounty", b.ID))
	default:
		sb.WriteString("This bounty is settled.\n")
	}
	sb.WriteString(ufmt.Sprintf("\n[Back to the board](%s)\n", RealmLink))
	return sb.String()
}

func renderProfile(addr address) string {
	now := time.Now().Unix()
	rep := peekRep(addr)
	var sb strings.Builder

	sb.WriteString(ufmt.Sprintf("# %s\n\n", addr.String()))
	sb.WriteString("## Reputation\n\n")
	sb.WriteString(ufmt.Sprintf("- **Bounties posted:** %d\n", rep.Posted))
	sb.WriteString(ufmt.Sprintf("- **Bounties completed:** %d\n", rep.Completed))
	sb.WriteString(ufmt.Sprintf("- **Earned as worker:** %s\n", bountylogic.FormatGNOT(rep.Earned)))
	sb.WriteString(ufmt.Sprintf("- **Paid out as poster:** %s\n", bountylogic.FormatGNOT(rep.PaidOut)))

	posted := collectBounties(func(b *bountylogic.Bounty) bool { return b.Poster == addr })
	if len(posted) > 0 {
		sb.WriteString("\n## Posted\n\n")
		for _, b := range posted {
			sb.WriteString(bountyLine(b, now))
		}
	}
	completed := collectBounties(func(b *bountylogic.Bounty) bool {
		return b.Claimer == addr && b.Status == bountylogic.StatusPaid
	})
	if len(completed) > 0 {
		sb.WriteString("\n## Completed\n\n")
		for _, b := range completed {
			sb.WriteString(bountyLine(b, now))
		}
	}
	sb.WriteString(ufmt.Sprintf("\n[Back to the board](%s)\n", RealmLink))
	return sb.String()
}

func bountyLine(b *bountylogic.Bounty, now int64) string {
	return ufmt.Sprintf("- [#%d %s](%s:bounty/%d) — **%s** · %s · %s · poster [%s](%s:profile/%s)\n",
		b.ID,
		sanitize.InlineText(b.Title),
		RealmLink, b.ID,
		bountylogic.FormatGNOT(b.Reward),
		b.Status.String(),
		bountylogic.Remaining(b.Deadline, now),
		shortAddr(b.Poster), RealmLink, b.Poster.String(),
	)
}

func actionLink(label, fn string, id int) string {
	return ufmt.Sprintf("- [%s](%s$help&func=%s&id=%d)\n", label, RealmLink, fn, id)
}

// collectBounties returns bounties matching keep, newest first, capped
// at 20 entries.
func collectBounties(keep func(*bountylogic.Bounty) bool) []*bountylogic.Bounty {
	var out []*bountylogic.Bounty
	size := bounties.Size()
	if size == 0 {
		return out
	}
	bounties.ReverseIterateByOffset(0, size, func(key string, value any) bool {
		b := value.(*bountylogic.Bounty)
		if keep(b) {
			out = append(out, b)
		}
		return len(out) >= 20
	})
	return out
}

func shortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

// looksLikeAddress is a cheap shape check for Render path segments; it
// keeps malformed input away from tree lookups and balance reads.
func looksLikeAddress(s string) bool {
	if len(s) != 40 || !strings.HasPrefix(s, "g1") {
		return false
	}
	for i := 2; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'z') {
			return false
		}
	}
	return true
}
