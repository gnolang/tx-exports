package bench

import (
	"strconv"
	"strings"
)

// realmPkgPath must match realm/gnomod.toml. It is used only to build gnoweb
// links; update both files together when the deploy path changes.
const realmPkgPath = "gno.land/r/g1rznfnc0l5ct00g280c8xeq57cy9frqleguyuhf/v2/bench"

const (
	boardPageSize   = 10
	jobBidPageSize  = 20
	profilePageSize = 10
	gnotUnit        = 1000000
)

// gnowebPath is the web path of this realm, without the gno.land prefix.
func gnowebPath() string {
	return "/" + strings.TrimPrefix(realmPkgPath, "gno.land/")
}

// helpLink builds a gnoweb help URL for one function. The argument pairs are
// optional prefilled parameters such as jobID=1.
func helpLink(function string, pairs ...string) string {
	out := gnowebPath() + "$help&func=" + function
	for i := 0; i+1 < len(pairs); i += 2 {
		out += "&" + pairs[i] + "=" + pairs[i+1]
	}
	return out
}

// viewLink builds a gnoweb link to a path under this realm. Gnoweb separates
// the package path from the Render argument with a colon.
func viewLink(path string) string {
	return gnowebPath() + ":" + path
}

// formatGnot renders an integer ugnot amount as GNOT with at most six decimal
// places. It never uses floating point.
func formatGnot(amount int64) string {
	if amount <= 0 {
		return "0 GNOT"
	}
	whole := amount / gnotUnit
	frac := amount % gnotUnit
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	digits := strconv.FormatInt(frac+gnotUnit, 10)[1:]
	digits = strings.TrimRight(digits, "0")
	return strconv.FormatInt(whole, 10) + "." + digits + " GNOT"
}

// mdEscape neutralizes markdown control characters in user-provided text.
func mdEscape(s string) string {
	out := ""
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '\\', '`', '*', '_', '[', ']', '#', '|':
			out += "\\" + s[i:i+1]
		case '<':
			out += "&lt;"
		case '>':
			out += "&gt;"
		case '\n', '\r':
			out += " "
		default:
			out += s[i : i+1]
		}
	}
	return out
}

// parseUint parses a bounded non-negative decimal from a path segment.
func parseUint(s string) int {
	if s == "" {
		return 0
	}
	v := 0
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return 0
		}
		v = v*10 + int(c-'0')
		if v > 1000000000 {
			return 0
		}
	}
	return v
}

// Render is the gnoweb entry point. It returns bounded markdown for the job
// board, one job, or one profile.
func Render(path string) string {
	raw := path
	if i := strings.IndexByte(raw, '?'); i >= 0 {
		raw = raw[:i]
	}
	raw = strings.Trim(raw, "/")
	if raw == "" {
		return renderJobList(true, 0)
	}

	parts := strings.Split(raw, "/")
	switch parts[0] {
	case "jobs":
		offset := 0
		if len(parts) > 1 {
			offset = parseUint(parts[1])
		}
		return renderJobList(false, offset)
	case "open":
		offset := 0
		if len(parts) > 1 {
			offset = parseUint(parts[1])
		}
		return renderJobList(true, offset)
	case "job":
		if len(parts) < 2 {
			return renderNotFound("Job")
		}
		id := parseUint(parts[1])
		offset := 0
		if len(parts) >= 4 && parts[2] == "bids" {
			offset = parseUint(parts[3])
		}
		return renderJob(id, offset)
	case "u":
		if len(parts) < 2 {
			return renderNotFound("Profile")
		}
		addr := address(parts[1])
		if !addr.IsValid() {
			return renderNotFound("Profile")
		}
		offset := 0
		if len(parts) > 2 {
			offset = parseUint(parts[2])
		}
		return renderProfile(addr, offset)
	case "people":
		offset := 0
		if len(parts) > 1 {
			offset = parseUint(parts[1])
		}
		return renderFreelancers(offset)
	default:
		return renderNotFound("Page")
	}
}

func renderNotFound(what string) string {
	return "# " + what + " not found\n\n[Back to the job board](" + viewLink("/jobs") + ")\n"
}

func renderJobList(openOnly bool, offset int) string {
	if offset < 0 {
		offset = 0
	}

	total := len(jobIDs)
	if openOnly && stats != nil {
		total = int(stats.OpenJobs)
	}

	out := "# Bench\n\n"
	out += "A Gno-native hiring bench. Clients escrow GNOT; freelancers bid with a commitment bond.\n\n"
	if stats != nil {
		out += "- Jobs posted: " + strconv.FormatInt(stats.JobsPosted, 10) + "\n"
		out += "- Jobs settled: " + strconv.FormatInt(stats.JobsCompleted, 10) + "\n"
		out += "- Paid to freelancers: " + formatGnot(stats.TotalPaid) + "\n"
		out += "- Disputed: " + strconv.FormatInt(stats.JobsDisputed, 10) + "\n\n"
	}
	if openOnly {
		out += "## Open jobs\n\n"
	} else {
		out += "## All jobs\n\n"
	}
	out += "[All jobs](" + viewLink("/jobs") + ") | [Open jobs](" + viewLink("/open") + ") | "
	out += "[Freelancers](" + viewLink("/people") + ") | "
	out += "[Post a job](" + helpLink("PostJob") + ")\n\n"

	if total == 0 {
		out += "No jobs on this page.\n\n"
	} else {
		skip := offset
		shown := 0
		for i := len(jobIDs) - 1; i >= 0 && shown < boardPageSize; i-- {
			job := jobs[jobIDs[i]]
			if job == nil {
				continue
			}
			if openOnly && job.State != JobOpen {
				continue
			}
			if skip > 0 {
				skip--
				continue
			}
			out += renderJobSummary(job)
			shown++
		}
		if shown == 0 {
			out += "No jobs on this page.\n\n"
		}
	}

	out += renderPager(offset, total, boardPageSize, func(o int) string {
		if openOnly {
			return viewLink("/open/" + strconv.Itoa(o))
		}
		return viewLink("/jobs/" + strconv.Itoa(o))
	})
	return out
}

func renderJobSummary(job *Job) string {
	out := "### [" + mdEscape(job.Title) + "](" + viewLink("/job/"+strconv.Itoa(job.ID)) + ")\n\n"
	out += "- Status: `" + jobStateName(job.State) + "`\n"
	if job.Category != "" {
		out += "- Category: " + mdEscape(job.Category) + "\n"
	}
	out += "- Budget: " + formatGnot(job.Budget) + "\n"
	out += "- Skills: " + mdEscape(job.Skills) + "\n"
	out += "- Client: [" + job.Client.String() + "](" + viewLink("/u/"+job.Client.String()) + ")\n"
	out += "- Bid deadline height: " + strconv.FormatInt(job.BidDeadlineHeight, 10) + "\n\n"
	return out
}

func renderJob(jobID, bidOffset int) string {
	job := jobs[jobID]
	if job == nil {
		return renderNotFound("Job")
	}

	out := "# " + mdEscape(job.Title) + "\n\n"
	out += "- Status: `" + jobStateName(job.State) + "`\n"
	if job.Category != "" {
		out += "- Category: " + mdEscape(job.Category) + "\n"
	}
	out += "- Client: [" + job.Client.String() + "](" + viewLink("/u/"+job.Client.String()) + ")\n"
	out += "- Arbiter: [" + job.Arbiter.String() + "](" + viewLink("/u/"+job.Arbiter.String()) + ")\n"
	out += "- Budget: " + formatGnot(job.Budget) + "\n"
	out += "- Escrow held: " + formatGnot(job.Escrow) + "\n"
	out += "- Skills: " + mdEscape(job.Skills) + "\n"
	out += "- Description hash: `" + job.DescriptionHash + "`\n"
	out += "- Bid deadline height: " + strconv.FormatInt(job.BidDeadlineHeight, 10) + "\n"
	if job.DeliveryDeadline > 0 {
		out += "- Delivery deadline height: " + strconv.FormatInt(job.DeliveryDeadline, 10) + "\n"
	}
	if job.SubmittedHeight > 0 {
		out += "- Submitted height: " + strconv.FormatInt(job.SubmittedHeight, 10) + "\n"
		out += "- Review deadline height: " + strconv.FormatInt(reviewDeadline(job), 10) + "\n"
		out += "- Deliverable hash: `" + job.DeliverableHash + "`\n"
	}
	if job.AcceptedBidID > 0 {
		out += "- Accepted bid: `" + strconv.Itoa(job.AcceptedBidID) + "`\n"
	}
	if job.DisputeDeadline > 0 {
		out += "- Dispute deadline height: " + strconv.FormatInt(job.DisputeDeadline, 10) + "\n"
		out += "- Dispute reason hash: `" + job.DisputeReasonHash + "`\n"
	}
	out += "\n"

	out += "## Timeline\n\n"
	out += "- Posted at height " + strconv.FormatInt(job.CreatedHeight, 10) + "\n"
	if job.AcceptedBidID > 0 && job.DeliveryDeadline > 0 {
		out += "- Bid accepted at height " + strconv.FormatInt(job.DeliveryDeadline-job.DeliveryWindowBlocks, 10) + "\n"
	}
	if job.SubmittedHeight > 0 {
		out += "- Work submitted at height " + strconv.FormatInt(job.SubmittedHeight, 10) + "\n"
	}
	if job.DisputeDeadline > 0 {
		out += "- Dispute opened at height " + strconv.FormatInt(job.DisputeDeadline-job.ReviewWindowBlocks, 10) + "\n"
	}
	out += "\n"

	out += "## Thread\n\n"
	anchors := threadAnchors[jobID]
	if len(anchors) == 0 {
		out += "No anchored messages yet.\n\n"
	} else {
		for i := len(anchors) - 1; i >= 0; i-- {
			a := anchors[i]
			out += "- `" + a.Head + "` anchored by [" + a.By.String() + "](" + viewLink("/u/"+a.By.String()) + ") at height " + strconv.FormatInt(a.Height, 10) + "\n"
		}
		out += "\n"
	}

	out += "## Bids\n\n"
	ids := bidsByJob[jobID]
	total := len(ids)
	if total == 0 {
		out += "No bids yet.\n\n"
	} else {
		shown := 0
		for i := bidOffset; i < total && shown < jobBidPageSize; i++ {
			bid := bids[ids[i]]
			if bid == nil {
				continue
			}
			out += renderBid(bid, job)
			shown++
		}
		if shown == 0 {
			out += "No bids on this page.\n\n"
		}
	}
	out += renderPager(bidOffset, total, jobBidPageSize, func(o int) string {
		return viewLink("/job/" + strconv.Itoa(jobID) + "/bids/" + strconv.Itoa(o))
	})

	out += "## Actions\n\n"
	out += renderActions(job)
	out += "\n[Back to the job board](" + viewLink("/jobs") + ")\n"
	return out
}

func renderBid(bid *Bid, job *Job) string {
	out := "### Bid #" + strconv.Itoa(bid.ID) + "\n\n"
	out += "- Freelancer: [" + bid.Freelancer.String() + "](" + viewLink("/u/"+bid.Freelancer.String()) + ")\n"
	out += "- Amount: " + formatGnot(bid.Amount) + "\n"
	out += "- Bond: " + formatGnot(bid.Bond) + "\n"
	out += "- State: `" + bidStateName(bid.State) + "`\n"
	out += "- Plan hash: `" + bid.PlanHash + "`\n"
	if job.State == JobOpen && bid.State == BidActive {
		out += "- [Accept this bid](" + helpLink("AcceptBid", "jobID", strconv.Itoa(job.ID), "bidID", strconv.Itoa(bid.ID)) + ")\n"
	}
	if bid.State == BidActive {
		out += "- [Withdraw this bid](" + helpLink("WithdrawBid", "bidID", strconv.Itoa(bid.ID)) + ")\n"
	}
	out += "\n"
	return out
}

func renderActions(job *Job) string {
	id := strconv.Itoa(job.ID)
	switch job.State {
	case JobOpen:
		return "- [Submit a bid](" + helpLink("SubmitBid", "jobID", id) + ")\n" +
			"- [Cancel this job](" + helpLink("CancelJob", "jobID", id) + ")\n"
	case JobAssigned:
		return "- [Submit work](" + helpLink("SubmitWork", "jobID", id) + ")\n" +
			"- [Claim abandonment](" + helpLink("ClaimAbandonment", "jobID", id) + ")\n" +
			"- [Raise a dispute](" + helpLink("RaiseDispute", "jobID", id) + ")\n"
	case JobSubmitted:
		return "- [Approve work](" + helpLink("ApproveWork", "jobID", id) + ")\n" +
			"- [Reject work](" + helpLink("RejectWork", "jobID", id) + ")\n" +
			"- [Claim review timeout](" + helpLink("ClaimReviewTimeout", "jobID", id) + ")\n" +
			"- [Raise a dispute](" + helpLink("RaiseDispute", "jobID", id) + ")\n"
	case JobDisputed:
		return "- [Resolve as arbiter](" + helpLink("ResolveDispute", "jobID", id) + ")\n" +
			"- [Resolve the timeout](" + helpLink("ResolveDisputeTimeout", "jobID", id) + ")\n"
	default:
		return "This job is settled. No further actions are available.\n"
	}
}

// renderFreelancers lists declared profiles newest first.
func renderFreelancers(offset int) string {
	if offset < 0 {
		offset = 0
	}
	total := len(profileAddresses)

	out := "# Freelancers\n\n"
	out += "Profiles published on chain. [Back to the job board](" + viewLink("/jobs") + ").\n\n"
	if total == 0 {
		out += "No profiles yet.\n\n"
	} else {
		shown := 0
		for i := total - 1 - offset; i >= 0 && shown < boardPageSize; i-- {
			addr := profileAddresses[i]
			p := userProfiles[addr]
			if p == nil {
				continue
			}
			out += "### [" + mdEscape(p.Name) + "](" + viewLink("/u/"+addr.String()) + ")\n\n"
			if p.Bio != "" {
				out += mdEscape(p.Bio) + "\n\n"
			}
			if p.Skills != "" {
				out += "- Skills: " + mdEscape(p.Skills) + "\n"
			}
			out += "- Rate: " + formatGnot(p.Rate) + "\n"
			out += "- Available: " + boolString(p.Available) + "\n\n"
			shown++
		}
		if shown == 0 {
			out += "No profiles on this page.\n\n"
		}
	}

	out += renderPager(offset, total, boardPageSize, func(o int) string {
		return viewLink("/people/" + strconv.Itoa(o))
	})
	return out
}

func renderProfile(addr address, offset int) string {
	if offset < 0 {
		offset = 0
	}

	ids := workIDsByAddress[addr]
	total := len(ids)
	var received, released, disputes int64
	if agg := profiles[addr]; agg != nil {
		received = agg.FreelancerEarned
		released = agg.ClientPaid
		disputes = agg.Disputes
	}

	out := "# Profile\n\n"
	if p := userProfiles[addr]; p != nil && p.Name != "" {
		out += "## " + mdEscape(p.Name) + "\n\n"
		if p.Bio != "" {
			out += mdEscape(p.Bio) + "\n\n"
		}
		if p.Skills != "" {
			out += "- Skills: " + mdEscape(p.Skills) + "\n"
		}
		out += "- Rate: " + formatGnot(p.Rate) + "\n"
		out += "- Available: " + boolString(p.Available) + "\n"
	}
	out += "- Address: `" + addr.String() + "`\n"
	out += "- Settled jobs: " + strconv.Itoa(total) + "\n"
	out += "- Received as freelancer: " + formatGnot(received) + "\n"
	out += "- Paid to freelancers as client: " + formatGnot(released) + "\n"
	out += "- Disputes: " + strconv.FormatInt(disputes, 10) + "\n\n"
	out += "## Work records\n\n"

	if total == 0 {
		out += "No settled work records yet.\n\n"
	} else {
		shown := 0
		for i := total - 1 - offset; i >= 0 && shown < profilePageSize; i-- {
			rec := workRecords[ids[i]]
			if rec == nil {
				continue
			}
			role := "client"
			if rec.Freelancer == addr {
				role = "freelancer"
			}
			out += "### [" + "Job #" + strconv.Itoa(rec.JobID) + "](" + viewLink("/job/"+strconv.Itoa(rec.JobID)) + ")\n\n"
			out += "- Role: `" + role + "`\n"
			out += "- Outcome: `" + mdEscape(rec.Outcome) + "`\n"
			out += "- Amount: " + formatGnot(rec.Amount) + "\n"
			out += "- Completed height: " + strconv.FormatInt(rec.CompletedHeight, 10) + "\n"
			out += "- Late: " + boolString(rec.Late) + "\n"
			if rec.DeliverableHash != "" {
				out += "- Deliverable hash: `" + rec.DeliverableHash + "`\n"
			}
			out += "\n"
			shown++
		}
		if shown == 0 {
			out += "No work records on this page.\n\n"
		}
	}

	out += renderPager(offset, total, profilePageSize, func(o int) string {
		return viewLink("/u/" + addr.String() + "/" + strconv.Itoa(o))
	})
	return out
}

// renderPager emits previous and next links for a bounded page.
func renderPager(offset, total, pageSize int, link func(int) string) string {
	if total <= 0 {
		return ""
	}
	out := strconv.Itoa(total) + " total.\n\n"
	if offset > 0 {
		prev := offset - pageSize
		if prev < 0 {
			prev = 0
		}
		out += "[Previous](" + link(prev) + ") "
	}
	if offset+pageSize < total {
		out += "[Next](" + link(offset+pageSize) + ") "
	}
	out += "\n\n"
	return out
}
