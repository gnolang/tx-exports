package bench

import "strconv"

const hexDigits = "0123456789abcdef"

// jsonQuote quotes and escapes a string for JSON output. It keeps output
// bounded and valid for arbitrary user-provided title and skills text.
func jsonQuote(s string) string {
	out := "\""
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			out += "\\\""
		case '\\':
			out += "\\\\"
		case '\n':
			out += "\\n"
		case '\r':
			out += "\\r"
		case '\t':
			out += "\\t"
		default:
			if c < 0x20 {
				out += "\\u00"
				hi := int(c >> 4)
				lo := int(c & 0x0f)
				out += hexDigits[hi : hi+1]
				out += hexDigits[lo : lo+1]
			} else {
				out += s[i : i+1]
			}
		}
	}
	return out + "\""
}

// joinStrings joins parts with sep without importing strings.
func joinStrings(parts []string, sep string) string {
	out := ""
	for i := 0; i < len(parts); i++ {
		if i > 0 {
			out += sep
		}
		out += parts[i]
	}
	return out
}

// jobJSONObject renders one job as a JSON object.
func jobJSONObject(job *Job) string {
	return "{" +
		"\"id\":" + strconv.Itoa(job.ID) +
		",\"client\":" + jsonQuote(job.Client.String()) +
		",\"title\":" + jsonQuote(job.Title) +
		",\"descriptionHash\":" + jsonQuote(job.DescriptionHash) +
		",\"category\":" + jsonQuote(job.Category) +
		",\"skills\":" + jsonQuote(job.Skills) +
		",\"budget\":" + strconv.FormatInt(job.Budget, 10) +
		",\"escrow\":" + strconv.FormatInt(job.Escrow, 10) +
		",\"bidDeadlineHeight\":" + strconv.FormatInt(job.BidDeadlineHeight, 10) +
		",\"deliveryDeadline\":" + strconv.FormatInt(job.DeliveryDeadline, 10) +
		",\"deliveryWindowBlocks\":" + strconv.FormatInt(job.DeliveryWindowBlocks, 10) +
		",\"reviewWindowBlocks\":" + strconv.FormatInt(job.ReviewWindowBlocks, 10) +
		",\"submittedHeight\":" + strconv.FormatInt(job.SubmittedHeight, 10) +
		",\"reviewDeadline\":" + strconv.FormatInt(reviewDeadline(job), 10) +
		",\"deliverableHash\":" + jsonQuote(job.DeliverableHash) +
		",\"arbiter\":" + jsonQuote(job.Arbiter.String()) +
		",\"state\":" + jsonQuote(jobStateName(job.State)) +
		",\"acceptedBidID\":" + strconv.Itoa(job.AcceptedBidID) +
		",\"createdHeight\":" + strconv.FormatInt(job.CreatedHeight, 10) +
		",\"disputeDeadline\":" + strconv.FormatInt(job.DisputeDeadline, 10) +
		",\"disputeReasonHash\":" + jsonQuote(job.DisputeReasonHash) +
		"}"
}

// bidJSONObject renders one bid as a JSON object.
func bidJSONObject(bid *Bid) string {
	return "{" +
		"\"id\":" + strconv.Itoa(bid.ID) +
		",\"jobID\":" + strconv.Itoa(bid.JobID) +
		",\"freelancer\":" + jsonQuote(bid.Freelancer.String()) +
		",\"amount\":" + strconv.FormatInt(bid.Amount, 10) +
		",\"bond\":" + strconv.FormatInt(bid.Bond, 10) +
		",\"planHash\":" + jsonQuote(bid.PlanHash) +
		",\"state\":" + jsonQuote(bidStateName(bid.State)) +
		",\"createdHeight\":" + strconv.FormatInt(bid.CreatedHeight, 10) +
		"}"
}

// JobJSON returns one job as JSON, or a bounded error object when it does not
// exist.
func JobJSON(id int) string {
	job := jobs[id]
	if job == nil {
		return "{\"error\":\"job not found\"}"
	}
	return jobJSONObject(job)
}

// JobsJSON returns a newest-first page of jobs as JSON. limit is clamped to
// 1..MaxPageSize. A negative or out-of-range offset yields an empty page.
func JobsJSON(offset, limit int) string {
	limit = clampLimit(limit)
	total := len(jobIDs)

	capHint := limit
	if total < capHint {
		capHint = total
	}
	items := make([]string, 0, capHint)
	if offset >= 0 && offset < total {
		for i := total - 1 - offset; i >= 0 && len(items) < limit; i-- {
			job := jobs[jobIDs[i]]
			if job != nil {
				items = append(items, jobJSONObject(job))
			}
		}
	}

	return "{" +
		"\"jobs\":[" + joinStrings(items, ",") + "]" +
		",\"offset\":" + strconv.Itoa(offset) +
		",\"limit\":" + strconv.Itoa(limit) +
		",\"total\":" + strconv.Itoa(total) +
		"}"
}

// BidsJSON returns a page of bids for one job in creation order. limit is
// clamped to 1..MaxPageSize. A negative or out-of-range offset yields an empty
// page.
func BidsJSON(jobID, offset, limit int) string {
	limit = clampLimit(limit)
	ids := bidsByJob[jobID]
	total := len(ids)

	capHint := limit
	if total < capHint {
		capHint = total
	}
	items := make([]string, 0, capHint)
	if offset >= 0 && offset < total {
		for i := offset; i < total && len(items) < limit; i++ {
			bid := bids[ids[i]]
			if bid != nil {
				items = append(items, bidJSONObject(bid))
			}
		}
	}

	return "{" +
		"\"jobID\":" + strconv.Itoa(jobID) +
		",\"bids\":[" + joinStrings(items, ",") + "]" +
		",\"offset\":" + strconv.Itoa(offset) +
		",\"limit\":" + strconv.Itoa(limit) +
		",\"total\":" + strconv.Itoa(total) +
		"}"
}

// workJSONObject renders one work record for a viewer address. The role says
// how the viewer participated in that job.
func workJSONObject(rec *WorkRecord, viewer address) string {
	role := "client"
	if rec.Freelancer == viewer {
		role = "freelancer"
	}
	return "{" +
		"\"jobID\":" + strconv.Itoa(rec.JobID) +
		",\"client\":" + jsonQuote(rec.Client.String()) +
		",\"freelancer\":" + jsonQuote(rec.Freelancer.String()) +
		",\"amount\":" + strconv.FormatInt(rec.Amount, 10) +
		",\"deliverableHash\":" + jsonQuote(rec.DeliverableHash) +
		",\"completedHeight\":" + strconv.FormatInt(rec.CompletedHeight, 10) +
		",\"outcome\":" + jsonQuote(rec.Outcome) +
		",\"late\":" + boolString(rec.Late) +
		",\"role\":" + jsonQuote(role) +
		"}"
}

// userProfileJSON renders one declared profile. It never mutates storage; an
// address that has not set a profile renders empty fields.
func userProfileJSON(addr address) string {
	p := userProfiles[addr]
	if p == nil {
		p = &UserProfile{}
	}
	return "{" +
		"\"address\":" + jsonQuote(addr.String()) +
		",\"name\":" + jsonQuote(p.Name) +
		",\"bio\":" + jsonQuote(p.Bio) +
		",\"skills\":" + jsonQuote(p.Skills) +
		",\"rate\":" + strconv.FormatInt(p.Rate, 10) +
		",\"available\":" + boolString(p.Available) +
		",\"updatedHeight\":" + strconv.FormatInt(p.UpdatedHeight, 10) +
		"}"
}

// ProfileOfJSON returns the declared profile for one address.
func ProfileOfJSON(addr address) string {
	return userProfileJSON(addr)
}

// FreelancersJSON returns a newest-first page of declared profiles. limit is
// clamped to 1..MaxPageSize. An address appears once no matter how often it
// updates its profile.
func FreelancersJSON(offset, limit int) string {
	limit = clampLimit(limit)
	total := len(profileAddresses)

	capHint := limit
	if total < capHint {
		capHint = total
	}
	items := make([]string, 0, capHint)
	if offset >= 0 && offset < total {
		for i := total - 1 - offset; i >= 0 && len(items) < limit; i-- {
			addr := profileAddresses[i]
			if userProfiles[addr] == nil {
				continue
			}
			items = append(items, userProfileJSON(addr))
		}
	}

	return "{" +
		"\"profiles\":[" + joinStrings(items, ",") + "]" +
		",\"offset\":" + strconv.Itoa(offset) +
		",\"limit\":" + strconv.Itoa(limit) +
		",\"total\":" + strconv.Itoa(total) +
		"}"
}

// BidsByAddressJSON returns a newest-first page of every bid an address has
// placed, across all jobs. limit is clamped to 1..MaxPageSize.
func BidsByAddressJSON(addr address, offset, limit int) string {
	limit = clampLimit(limit)
	ids := bidIDsByAddress[addr]
	total := len(ids)

	capHint := limit
	if total < capHint {
		capHint = total
	}
	items := make([]string, 0, capHint)
	if offset >= 0 && offset < total {
		for i := total - 1 - offset; i >= 0 && len(items) < limit; i-- {
			bid := bids[ids[i]]
			if bid == nil {
				continue
			}
			items = append(items, bidJSONObject(bid))
		}
	}

	return "{" +
		"\"address\":" + jsonQuote(addr.String()) +
		",\"bids\":[" + joinStrings(items, ",") + "]" +
		",\"offset\":" + strconv.Itoa(offset) +
		",\"limit\":" + strconv.Itoa(limit) +
		",\"total\":" + strconv.Itoa(total) +
		"}"
}

// ReputationJSON returns a compact, stable reputation record intended for
// other realms to import. It is read-only and never mutates storage.
func ReputationJSON(addr address) string {
	var jobs, earned, late, disputes int64
	if p := profiles[addr]; p != nil {
		jobs = p.FreelancerJobs
		earned = p.FreelancerEarned
		late = p.FreelancerLate
		disputes = p.Disputes
	}
	return "{" +
		"\"address\":" + jsonQuote(addr.String()) +
		",\"jobs\":" + strconv.FormatInt(jobs, 10) +
		",\"earned\":" + strconv.FormatInt(earned, 10) +
		",\"late\":" + strconv.FormatInt(late, 10) +
		",\"disputes\":" + strconv.FormatInt(disputes, 10) +
		"}"
}

// profileStatsJSON renders the aggregate counters for addr. It never mutates
// storage; an address with no activity renders zeros.
func profileStatsJSON(addr address) string {
	p := profiles[addr]
	if p == nil {
		p = &ProfileAgg{}
	}
	return "{" +
		"\"clientJobs\":" + strconv.FormatInt(p.ClientJobs, 10) +
		",\"clientPaid\":" + strconv.FormatInt(p.ClientPaid, 10) +
		",\"freelancerJobs\":" + strconv.FormatInt(p.FreelancerJobs, 10) +
		",\"freelancerEarned\":" + strconv.FormatInt(p.FreelancerEarned, 10) +
		",\"freelancerLate\":" + strconv.FormatInt(p.FreelancerLate, 10) +
		",\"disputes\":" + strconv.FormatInt(p.Disputes, 10) +
		"}"
}

// ProfileJSON returns a newest-first page of work records where addr is the
// client or the freelancer, plus that address's lifetime aggregates. limit is
// clamped to 1..MaxPageSize. The per-address index keeps the cost proportional
// to the address's own records, not to every job ever posted.
func ProfileJSON(addr address, offset, limit int) string {
	limit = clampLimit(limit)
	ids := workIDsByAddress[addr]
	total := len(ids)

	capHint := limit
	if total < capHint {
		capHint = total
	}
	items := make([]string, 0, capHint)
	if offset >= 0 && offset < total {
		for i := total - 1 - offset; i >= 0 && len(items) < limit; i-- {
			rec := workRecords[ids[i]]
			if rec == nil {
				continue
			}
			items = append(items, workJSONObject(rec, addr))
		}
	}

	return "{" +
		"\"address\":" + jsonQuote(addr.String()) +
		",\"profile\":" + userProfileJSON(addr) +
		",\"records\":[" + joinStrings(items, ",") + "]" +
		",\"stats\":" + profileStatsJSON(addr) +
		",\"offset\":" + strconv.Itoa(offset) +
		",\"limit\":" + strconv.Itoa(limit) +
		",\"total\":" + strconv.Itoa(total) +
		"}"
}

// threadAnchorJSON renders one anchored thread head.
func threadAnchorJSON(a *ThreadAnchor) string {
	return "{" +
		"\"head\":" + jsonQuote(a.Head) +
		",\"by\":" + jsonQuote(a.By.String()) +
		",\"height\":" + strconv.FormatInt(a.Height, 10) +
		"}"
}

// ThreadJSON returns the anchored heads for one job in the order they were
// recorded. Each head commits to every message before it.
func ThreadJSON(jobID int) string {
	anchors := threadAnchors[jobID]
	items := make([]string, 0, len(anchors))
	for i := 0; i < len(anchors); i++ {
		items = append(items, threadAnchorJSON(anchors[i]))
	}
	return "{" +
		"\"jobID\":" + strconv.Itoa(jobID) +
		",\"anchors\":[" + joinStrings(items, ",") + "]" +
		",\"total\":" + strconv.Itoa(len(anchors)) +
		"}"
}

// StatsJSON returns lifetime marketplace counters. They are maintained
// incrementally, so the cost does not grow with the number of jobs.
func StatsJSON() string {
	s := stats
	if s == nil {
		s = &Stats{}
	}
	return "{" +
		"\"jobsPosted\":" + strconv.FormatInt(s.JobsPosted, 10) +
		",\"jobsCompleted\":" + strconv.FormatInt(s.JobsCompleted, 10) +
		",\"jobsDisputed\":" + strconv.FormatInt(s.JobsDisputed, 10) +
		",\"jobsAbandoned\":" + strconv.FormatInt(s.JobsAbandoned, 10) +
		",\"jobsCancelled\":" + strconv.FormatInt(s.JobsCancelled, 10) +
		",\"openJobs\":" + strconv.FormatInt(s.OpenJobs, 10) +
		",\"totalPaid\":" + strconv.FormatInt(s.TotalPaid, 10) +
		",\"totalBondForfeited\":" + strconv.FormatInt(s.TotalBondForfeited, 10) +
		"}"
}
