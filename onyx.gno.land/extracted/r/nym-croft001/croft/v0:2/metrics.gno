package croft

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-croft001/feed/v0"
	"gno.land/r/nym-croft001/guestbook/v0"
	"gno.land/r/nym-croft001/poll/v0"
	"gno.land/r/nym-croft001/rsvp/v0"
	"gno.land/r/nym-croft001/tipjar/v0"
)

// Metrics tracks on-chain adoption and retention evidence (Blueprint §6.6).
// Admins and team seed wallets are excluded from external actor counters.
type Metrics struct {
	UniqueActors avl.Tree // external addresses that made any host write -> true
	ByFunction   avl.Tree // fn name -> int count
	ImportsKnown []string // third-party widget kinds registered
}

var (
	metrics     Metrics
	teamWallets avl.Tree // admin/team addresses excluded from external counters -> true
)

func recordAction(caller address, fn string) {
	recordFunctionCall(fn)
	if !teamWallets.Has(caller.String()) && !admins.Has(caller.String()) {
		metrics.UniqueActors.Set(caller.String(), true)
	}
}

func recordFunctionCall(fn string) {
	prev := 0
	if v := metrics.ByFunction.Get(fn); v != nil {
		prev = v.(int)
	}
	metrics.ByFunction.Set(fn, prev+1)
}

func isTeam(addr address) bool {
	return admins.Has(addr.String()) || teamWallets.Has(addr.String())
}

func countPageBreakdown() (total, visible, externalVisible int) {
	for _, h := range pageOrder {
		p := getPage(h)
		if p == nil {
			continue
		}
		total++
		if !p.Hidden {
			visible++
			if !isTeam(p.Owner) {
				externalVisible++
			}
		}
	}
	return total, visible, externalVisible
}

func renderMetrics() string {
	totalPages, visiblePages, externalPages := countPageBreakdown()
	gbSigns, gbSigners := guestbook.Stats()
	tipCount, tippers, tipVolume := tipjar.Stats()
	feedPosts := feed.Stats()
	feedLikes, feedReplies, feedEngagers := feed.EngagementStats()
	pollVotes, pollVoters := poll.Stats()
	rsvpCount, rsvpAttendees := rsvp.Stats()

	var b strings.Builder
	b.WriteString("# 📊 Croft Metrics\n\n")
	b.WriteString("Live on-chain adoption & retention counters. Admin and team seed wallets are excluded from external counts.\n\n")

	b.WriteString("## Summary\n\n")
	b.WriteString("| Metric | Value |\n")
	b.WriteString("|---|---|\n")
	b.WriteString("| Visible pages (external) | " + strconv.Itoa(externalPages) + " |\n")
	b.WriteString("| Visible pages (total incl. team) | " + strconv.Itoa(visiblePages) + " (created: " + strconv.Itoa(totalPages) + ") |\n")
	b.WriteString("| Unique external page actors | " + strconv.Itoa(metrics.UniqueActors.Size()) + " |\n")
	b.WriteString("| Guestbook signatures (non-owner) | " + strconv.Itoa(gbSigns) + " (unique signers: " + strconv.Itoa(gbSigners) + ") |\n")
	b.WriteString("| Tips & campaign funds forwarded (non-owner) | " + strconv.Itoa(tipCount) + " (unique tippers: " + strconv.Itoa(tippers) + ", volume: " + formatUgnot(tipVolume) + " GNOT) |\n")
	b.WriteString("| Poll votes (non-owner) | " + strconv.Itoa(pollVotes) + " (unique voters: " + strconv.Itoa(pollVoters) + ") |\n")
	b.WriteString("| Event RSVPs (non-owner) | " + strconv.Itoa(rsvpCount) + " (unique attendees: " + strconv.Itoa(rsvpAttendees) + ") |\n")
	b.WriteString("| Updates & community posts | " + strconv.Itoa(feedPosts) + " (❤️ " + strconv.Itoa(feedLikes) + " likes, 💬 " + strconv.Itoa(feedReplies) + " replies, " + strconv.Itoa(feedEngagers) + " engagers) |\n")
	b.WriteString("| Third-party widget kinds registered | " + strconv.Itoa(len(metrics.ImportsKnown)) + " |\n\n")

	if len(metrics.ImportsKnown) > 0 {
		b.WriteString("## Third-party widgets\n\n")
		for _, k := range metrics.ImportsKnown {
			b.WriteString("- `" + k + "`\n")
		}
		b.WriteByte('\n')
	}

	b.WriteString("## Calls by function\n\n")
	b.WriteString("| Function | Calls |\n")
	b.WriteString("|---|---|\n")
	hasCalls := false
	metrics.ByFunction.Iterate("", "", func(key string, val any) bool {
		hasCalls = true
		b.WriteString("| `" + key + "` | " + strconv.Itoa(val.(int)) + " |\n")
		return false
	})
	if !hasCalls {
		b.WriteString("| _(none yet)_ | 0 |\n")
	}

	b.WriteString("\n[← Back to Croft](" + relativeRealmPath + ") · [Build yours](" + relativeRealmPath + ":build) · [Widget catalog](" + relativeRealmPath + ":catalog)\n")
	return b.String()
}

func formatUgnot(ugnot int64) string {
	const unit = int64(1_000_000)
	whole := ugnot / unit
	frac := ugnot % unit
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac, 10)
	if len(fs) < 6 {
		fs = strings.Repeat("0", 6-len(fs)) + fs
	}
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs
}
