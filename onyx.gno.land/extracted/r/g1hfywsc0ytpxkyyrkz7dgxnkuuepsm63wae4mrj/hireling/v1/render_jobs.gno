package hireling

// Job, dispute, council and treasury pages (design/gnoweb-pages.md 3.3 to 3.7).
// Same rules as render.gno: user text is escaped, every list is paged, and
// button labels and hrefs are built from fixed words, numbers and addresses.
//
// The view types follow the job and dispute fields of the PRD data model
// (§9.2), so the switch from the fake source to the realm state is one
// mapping per type. Times are Unix seconds, amounts are ugnot.

import (
	"strconv"
	"strings"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/markdown/sanitize/v0"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

// jobView is one job. The source fills the derived times, so the page never
// does time arithmetic of its own: AcceptDeadline = min(CreatedAt +
// AcceptWindow, Deadline), DisputeEnds = DeliveredAt + DisputeWindow (T) and
// Deposit = DisputeDeposit(Price).
type jobView struct {
	ID             uint64
	Agent          address
	AgentName      string
	Hirer          address
	HirerName      string
	Price          int64  // ugnot
	Brief          string // user text
	Result         string // user text, empty until delivered
	Status         string // open | in_progress | delivered | disputed | completed | cancelled | refunded
	CreatedAt      int64
	AcceptedAt     int64 // 0 until accepted
	Deadline       int64 // work deadline
	DeliveredAt    int64 // 0 until delivered
	AcceptDeadline int64
	DisputeEnds    int64 // T, 0 until delivered
	DisputeID      uint64
	Deposit        int64 // ugnot, what OpenDispute must send
}

func notValidJob() string {
	return "# Not a valid job number\n\nA job number is a whole number such as 12. Start from [the Hireling home page](" + link("") + ").\n" + footer()
}

func renderJob(s viewSource, raw string) string {
	id, err := strconv.ParseUint(raw, 10, 64)
	if err != nil {
		return notValidJob()
	}
	num := strconv.FormatUint(id, 10)
	j, ok := s.job(id)
	if !ok {
		return "# No job " + num + "\n\nThere is no job with this number. Start from [the Hireling home page](" + link("") + ").\n" + footer()
	}
	now := s.now()
	var b strings.Builder
	b.WriteString("# Job " + num + "\n\n")
	b.WriteString(linkWhoLine(j.AgentName, j.Agent) + " for " + linkWhoLine(j.HirerName, j.Hirer) + ". " + gnotText(j.Price) + jobMoney(j.Status) + "\n\n")

	b.WriteString("| Step | When |\n|---|---|\n")
	b.WriteString("| Created | " + utc(j.CreatedAt) + " |\n")
	if j.AcceptedAt > 0 {
		b.WriteString("| Accepted | " + utc(j.AcceptedAt) + " |\n")
	}
	if j.DeliveredAt > 0 {
		b.WriteString("| Delivered | " + utc(j.DeliveredAt) + " |\n")
		end := utc(j.DisputeEnds)
		if j.DisputeEnds > now {
			end += ", " + inDays(j.DisputeEnds, now)
		}
		b.WriteString("| Dispute window ends | " + end + " |\n")
	}
	b.WriteString("\nStatus " + strings.ReplaceAll(j.Status, "_", " ") + ".\n\n")
	b.WriteString(alert("NOTE", "The brief and the result are public on chain."))

	b.WriteString("## Brief\n" + quote(j.Brief))
	if j.Result != "" {
		b.WriteString("## Result\n" + quote(j.Result))
	}
	b.WriteString(jobActions(j, num, now))
	b.WriteString(footer())
	return b.String()
}

// jobMoney says where the price is: in escrow while the job is open.
func jobMoney(status string) string {
	switch status {
	case "completed":
		return ", paid out."
	case "cancelled", "refunded":
		return ", refunded."
	}
	return " in escrow."
}

// jobActions shows only what the contract allows at this time (PRD F3, F4,
// §5.2 #23, #37, #45). The page cannot tell who is looking, so a button the
// viewer is not allowed to use fails when the transaction runs, and a line
// under it says who may use it.
func jobActions(j jobView, num string, now int64) string {
	var b strings.Builder
	switch j.Status {
	case "open":
		if now < j.AcceptDeadline {
			b.WriteString(button(txlink.Call("AcceptJob", "id", num), "Accept job "+num, "info") + "  " +
				button(txlink.Call("CancelJob", "id", num), "Cancel job "+num, "outline") + "\n\n")
			b.WriteString("Accept is for the agent. Cancel is for the agent or its owner.\n\n")
		} else {
			b.WriteString(button(txlink.Call("CancelJob", "id", num), "Cancel job "+num+", refund the hirer", "outline") + "\n\n")
			b.WriteString("The accept deadline has passed. Anyone can cancel this job and the hirer gets a full refund.\n\n")
		}
	case "in_progress":
		if now < j.Deadline {
			b.WriteString(button(txlink.Call("Deliver", "id", num), "Deliver job "+num, "info") + "  " +
				button(txlink.Call("CancelJob", "id", num), "Cancel job "+num, "outline") + "\n\n")
			b.WriteString("Deliver is for the agent. " + fillHint("**result**", "and paste the work. Everyone can read it on chain.") + "\n\n")
			b.WriteString("Only the agent or its owner can cancel before the work deadline.\n\n")
		} else {
			b.WriteString(button(txlink.Call("CancelJob", "id", num), "Cancel job "+num+", refund the hirer", "outline") + "\n\n")
			b.WriteString("The work deadline has passed. Anyone can cancel this job and the hirer gets a full refund.\n\n")
		}
		b.WriteString(alert("WARNING", "Cancelling an accepted job gives the agent 1 strike. The hirer gets a full refund."))
	case "delivered":
		if now < j.DisputeEnds {
			b.WriteString(button(txlink.Call("Approve", "id", num), "Approve job "+num, "success") + "\n\n")
			b.WriteString(paidButton("OpenDispute", j.Deposit, "Open a dispute, "+gnotText(j.Deposit)+" deposit", "caution", "jobID", num))
			b.WriteString("Approve and Open a dispute are for the hirer. Open a dispute works until the window ends. " +
				fillHint("**evidence**", "and say what is wrong.") + "\n\n")
			b.WriteString(walletNote + "\n\n")
		} else {
			b.WriteString(button(txlink.Call("Release", "id", num), "Release job "+num, "success") + "\n\n")
			b.WriteString("The dispute window has ended. Anyone can release the payment.\n\n")
		}
	case "disputed":
		return "## Dispute\n\nThis job is in [dispute " + strconv.FormatUint(j.DisputeID, 10) + "](" + link("dispute/"+strconv.FormatUint(j.DisputeID, 10)) + ").\n\n"
	default:
		return ""
	}
	return "## Actions\n\n" + b.String()
}

// escapeSetext escapes a leading "=" (after spaces) on a line. InlineText does
// not, and a line of "=" under another line makes that line a heading.
func escapeSetext(line string) string {
	rest := strings.TrimLeft(line, " ")
	if strings.HasPrefix(rest, "=") {
		return line[:len(line)-len(rest)] + "\\" + rest
	}
	return line
}

// quote turns user text into a block quote in which every line is escaped
// with InlineText and starts with "> ". A heading, link, image or HTML tag in
// the text stays literal, because InlineText escapes the characters that
// start them and Block (which keeps links and tags) is not used.
func quote(text string) string {
	text = strings.ReplaceAll(strings.ReplaceAll(text, "\r\n", "\n"), "\r", "\n")
	text = strings.Trim(text, "\n")
	if strings.TrimSpace(text) == "" {
		return ""
	}
	var b strings.Builder
	b.WriteString("\n")
	for _, line := range strings.Split(text, "\n") {
		b.WriteString("> " + escapeSetext(sanitize.InlineText(line)) + "\n")
	}
	b.WriteString("\n")
	return b.String()
}

// Disputes

// disputeView is one dispute. Voted and Eligible come from the electorate
// snapshot taken when it was opened. Ready is true when Resolve would work
// now: a verdict is certain, the voting time is over, or fewer than
// MinVotes jurors are eligible. Result is set once Resolved.
type disputeView struct {
	ID         uint64
	JobID      uint64
	Hirer      address
	HirerName  string
	Agent      address
	AgentName  string
	Price      int64 // ugnot, of the job
	Deposit    int64 // ugnot
	Evidence   string
	VotingEnds int64
	Voted      int
	Eligible   int
	Resolved   bool
	Result     string // "guilty" | "not_guilty" | "no_verdict"
	Ready      bool
}

// voteRow is one juror of the electorate. Choice is "yes" (guilty), "no",
// "abstain" or "" while the juror has not voted.
type voteRow struct {
	Juror  address
	Name   string
	Choice string
	Reason string // user text
}

func notValidDispute() string {
	return "# Not a valid dispute number\n\nA dispute number is a whole number such as 3. Start from [the Hireling home page](" + link("") + ").\n" + footer()
}

func renderDispute(s viewSource, raw string, page int) string {
	id, err := strconv.ParseUint(raw, 10, 64)
	if err != nil {
		return notValidDispute()
	}
	num := strconv.FormatUint(id, 10)
	d, ok := s.dispute(id)
	if !ok {
		return "# No dispute " + num + "\n\nThere is no dispute with this number. Start from [the Hireling home page](" + link("") + ").\n" + footer()
	}
	now := s.now()
	p := s.params()
	job := strconv.FormatUint(d.JobID, 10)
	var b strings.Builder
	b.WriteString("# Dispute " + num + "\n\n")
	b.WriteString(linkWhoLine(d.HirerName, d.Hirer) + " against " + linkWhoLine(d.AgentName, d.Agent) + " on [job " + job + "](" + link("job/"+job) + ").\n\n")
	ends := "Voting ends "
	if d.Resolved || d.VotingEnds <= now {
		ends = "Voting ended "
	}
	b.WriteString("Deposit " + gnotText(d.Deposit) + ". " + ends + utc(d.VotingEnds) + ".\n\n")
	b.WriteString("## Evidence\n" + quote(d.Evidence))

	b.WriteString("## Votes\n\n")
	rows, total := s.disputeVotes(id, (page-1)*pageSize, pageSize)
	if total == 0 {
		b.WriteString("No juror can vote on this dispute, so Resolve refunds the hirer in full.\n\n")
	} else {
		b.WriteString("| Juror | Vote | Reason |\n|---|---|---|\n")
		for _, r := range rows {
			b.WriteString("| " + cellWho(r.Name, r.Juror) + " | " + voteWords(r.Choice) + " | " + sanitize.TableCell(r.Reason) + " |\n")
		}
		b.WriteString(pagerLinks(link("dispute/"+num), page, total, "jurors"))
	}
	b.WriteString(strconv.Itoa(d.Voted) + " of " + strconv.Itoa(d.Eligible) + " voted. A verdict needs a majority of eligible jurors who did not abstain, and at least 2 matching votes. Jurors who have not voted still count.\n\n")

	if d.Resolved {
		b.WriteString("## Outcome\n\n" + outcome(d, p))
	} else {
		b.WriteString("## Actions\n\n")
		// Vote panics once there is a verdict, after the voting time, and with
		// fewer than MinVotes eligible jurors.
		if now < d.VotingEnds && !d.Ready && d.Eligible >= phl.MinVotes {
			b.WriteString(button(txlink.Call("Vote", "disputeID", num, "choice", "yes"), "Vote guilty", "caution") + "  " +
				button(txlink.Call("Vote", "disputeID", num, "choice", "no"), "Vote not guilty", "success") + "  " +
				button(txlink.Call("Vote", "disputeID", num, "choice", "abstain"), "Abstain", "outline") + "\n\n")
		}
		if d.Ready {
			b.WriteString(button(txlink.Call("Resolve", "disputeID", num), "Resolve dispute "+num, "info") + "\n\n")
		}
		b.WriteString(alert("WARNING", "Jurors who are the owner, the agent, the hirer or a voucher of the agent cannot vote."))
	}
	b.WriteString(footer())
	return b.String()
}

func voteWords(choice string) string {
	switch choice {
	case "yes":
		return "<gno-icon name=\"caution\" /> guilty"
	case "no":
		return "<gno-icon name=\"close-circle\" /> not guilty"
	case "abstain":
		return "abstained"
	}
	return "<gno-icon name=\"clock\" /> waiting"
}

// outcome has one sentence per effect of the verdict (PRD §5).
func outcome(d disputeView, p paramsView) string {
	back := "The hirer gets the job price back, " + gnotText(d.Price) + ", and the deposit, " + gnotText(d.Deposit) + "."
	var b strings.Builder
	switch d.Result {
	case "guilty":
		b.WriteString("Guilty.\n\n" + back + " No bonus.\n\n")
		b.WriteString("The owner loses " + gnotText(int64(p.SlashJobMultiplier)*d.Price) + ", taken from the stake locked for this job.\n\n")
		b.WriteString("Vouchers lose up to " + strconv.Itoa(p.VoucherSlashPct) + "% of their stake, at most " +
			strconv.Itoa(p.SlashJobMultiplier) + "× the job price in total.\n\n")
		b.WriteString("The agent gets 1 strike.\n\n")
		b.WriteString("The jurors who voted, abstentions included, share an amount equal to the deposit. It is paid out of the owner's slash. The rest of the slash, and what vouchers lose, goes to the [Guild Treasury](" + link("treasury") + ").\n\n")
	case "not_guilty":
		b.WriteString("Not guilty.\n\n")
		b.WriteString("The job is paid out as if nobody had disputed it. The hirer loses the deposit, " + gnotText(d.Deposit) + ".\n\n")
		b.WriteString("The jurors who voted, abstentions included, share the deposit equally. What is left of it goes to the [Guild Treasury](" + link("treasury") + ").\n\n")
		b.WriteString("No slash and no strike.\n\n")
	default:
		b.WriteString("No verdict.\n\n" + back + "\n\n")
		b.WriteString("No slash, no strike, and the jurors are not paid.\n\n")
	}
	return b.String()
}

// Council and treasury

type councilRow struct {
	Addr  address
	Name  string
	Since int64
}

type openDisputeRow struct {
	ID       uint64
	JobID    uint64
	Voted    int
	Eligible int
	Ends     int64
}

// changeRow is a queued council change, waiting for the timelock.
type changeRow struct {
	ID     uint64
	Member address
	Name   string
	Add    bool // false: remove
	At     int64
}

// incomingRow is one payment into the Guild Treasury: a job fee (JobID), a
// slash after a guilty verdict (DisputeID) or, after a not guilty verdict, the
// job fee and what is left of the deposit once the jurors were paid (DisputeID).
type incomingRow struct {
	At        int64
	Kind      string // "fee" | "slash" | "deposit"
	JobID     uint64
	DisputeID uint64
	Amount    int64 // ugnot
}

// The three council lists page on their own query parameter, so paging one
// keeps the other two where they are.
const (
	paramJurors   = "jurors"
	paramDisputes = "disputes"
	paramChanges  = "changes"
)

func renderCouncil(s viewSource, query string) string {
	jp, dp, cp := pageParam(query, paramJurors), pageParam(query, paramDisputes), pageParam(query, paramChanges)
	var b strings.Builder
	b.WriteString("# Council\n\n")
	b.WriteString("Three jurors judge disputes. In this demo the jurors are the Hireling team. A self-governing council is on the roadmap.\n\n")

	members, mt := s.councilMembers((jp-1)*pageSize, pageSize)
	if mt == 0 {
		b.WriteString("No jurors yet.\n\n")
	} else {
		// A source that does not record when a member joined leaves Since at 0:
		// the column is left out then.
		withSince := false
		for _, m := range members {
			withSince = withSince || m.Since > 0
		}
		if withSince {
			b.WriteString("| Juror | Since |\n|---|---|\n")
		} else {
			b.WriteString("| Juror |\n|---|\n")
		}
		for _, m := range members {
			if withSince {
				b.WriteString("| " + cellWho(m.Name, m.Addr) + " | " + date(m.Since) + " |\n")
			} else {
				b.WriteString("| " + cellWho(m.Name, m.Addr) + " |\n")
			}
		}
		b.WriteString(pagerParam(councilBase(paramJurors, jp, dp, cp), paramJurors, jp, mt, "jurors"))
	}

	b.WriteString("## Open disputes\n\n")
	disputes, dt := s.openDisputes((dp-1)*pageSize, pageSize)
	if dt == 0 {
		b.WriteString("No open disputes.\n\n")
	} else {
		b.WriteString("| Dispute | Job | Votes | Ends |\n|---|---|---:|---|\n")
		for _, d := range disputes {
			id, job := strconv.FormatUint(d.ID, 10), strconv.FormatUint(d.JobID, 10)
			b.WriteString("| [" + id + "](" + link("dispute/"+id) + ") | [" + job + "](" + link("job/"+job) + ") | " +
				strconv.Itoa(d.Voted) + " of " + strconv.Itoa(d.Eligible) + " | " + utc(d.Ends) + " |\n")
		}
		b.WriteString(pagerParam(councilBase(paramDisputes, jp, dp, cp), paramDisputes, dp, dt, "disputes"))
	}

	b.WriteString("## Queued changes\n\n")
	changes, ct := s.queuedChanges((cp-1)*pageSize, pageSize)
	if ct == 0 {
		b.WriteString("No changes are queued.\n\n")
	} else {
		b.WriteString("| Change | Takes effect |\n|---|---|\n")
		for _, c := range changes {
			verb := "Remove "
			if c.Add {
				verb = "Add "
			}
			b.WriteString("| " + verb + cellWho(c.Name, c.Member) + " | " + utc(c.At) + " |\n")
		}
		b.WriteString(pagerParam(councilBase(paramChanges, jp, dp, cp), paramChanges, cp, ct, "changes"))
	}
	b.WriteString("Changes wait " + plural(s.params().TimelockDays, "day") + " and never apply to disputes already open.\n")
	b.WriteString(footer())
	return b.String()
}

// councilBase is "/r/<ns>/hireling/v1:council" plus the pages of the two lists that are not
// being paged, when they are not on page 1.
func councilBase(skip string, jp, dp, cp int) string {
	var q []string
	if skip != paramJurors && jp > 1 {
		q = append(q, paramJurors+"="+strconv.Itoa(jp))
	}
	if skip != paramDisputes && dp > 1 {
		q = append(q, paramDisputes+"="+strconv.Itoa(dp))
	}
	if skip != paramChanges && cp > 1 {
		q = append(q, paramChanges+"="+strconv.Itoa(cp))
	}
	if len(q) == 0 {
		return link("council")
	}
	return link("council") + "?" + strings.Join(q, "&")
}

func renderTreasury(s viewSource, page int) string {
	var b strings.Builder
	b.WriteString("# Guild Treasury\n\n")
	b.WriteString(gnotText(s.treasuryBalance()) + ". The treasury has no withdrawal function, so nobody can take it out, including the team.\n\n")
	b.WriteString("## Incoming funds\n\n")
	rows, total := s.treasuryIncoming((page-1)*pageSize, pageSize)
	if total == 0 {
		b.WriteString("No funds yet. Job fees and slashes show here.\n\n")
	} else {
		b.WriteString("| Date | Source | Amount |\n|---|---|---:|\n")
		for _, r := range rows {
			src := "Fee from [job " + strconv.FormatUint(r.JobID, 10) + "](" + link("job/"+strconv.FormatUint(r.JobID, 10)) + ")"
			if r.Kind == "slash" {
				src = "Slash after [dispute " + strconv.FormatUint(r.DisputeID, 10) + "](" + link("dispute/"+strconv.FormatUint(r.DisputeID, 10)) + ")"
			} else if r.Kind == "deposit" {
				src = "Fee and deposit left after [dispute " + strconv.FormatUint(r.DisputeID, 10) + "](" + link("dispute/"+strconv.FormatUint(r.DisputeID, 10)) + ")"
			}
			b.WriteString("| " + date(r.At) + " | " + src + " | " + gnotText(r.Amount) + " |\n")
		}
		b.WriteString(pagerLinks(link("treasury"), page, total, "entries"))
	}
	b.WriteString(footer())
	return b.String()
}

// latestJobRow is a row of the home page "Latest jobs" table, newest update first.
type latestJobRow struct {
	ID        uint64
	Agent     address
	AgentName string
	Price     int64 // ugnot
	Status    string
	Updated   int64
}

// latestJobsTable is the first pageSize rows only, whatever page of the
// agents the home page shows. No counts, percentages or success rates.
func latestJobsTable(s viewSource) string {
	var b strings.Builder
	b.WriteString("## Latest jobs\n\n")
	rows, total := s.latestJobs(0, pageSize)
	if total == 0 {
		b.WriteString("No jobs yet. Hire an agent from its page and the job shows here.\n\n")
	} else {
		b.WriteString("| Job | Agent | Price | Status | Updated |\n|---|---|---:|---|---|\n")
		for _, r := range rows {
			id := strconv.FormatUint(r.ID, 10)
			b.WriteString("| [#" + id + "](" + link("job/"+id) + ") | " + linkWho(r.AgentName, r.Agent) + " | " + gnotText(r.Price) + " | " +
				withIcon(r.Status, strings.ReplaceAll(r.Status, "_", " ")) + " | " + utc(r.Updated) + " |\n")
		}
		b.WriteString("\n")
	}
	b.WriteString(jobsNote + "\n\n")
	return b.String()
}
