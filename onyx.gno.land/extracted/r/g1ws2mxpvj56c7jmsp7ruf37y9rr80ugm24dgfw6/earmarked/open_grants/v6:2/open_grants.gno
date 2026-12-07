// Package open_grants is a policy realm where anyone on Gno.land can apply for a
// micro-grant paid to their own address. A review committee of one to seven reviewers
// decides by quorum: each reviewer approves in full, approves a smaller amount with a
// reason, or rejects. Nobody reviews their own application.
//
// Open applications hold real money, so the lane bounds them: one open application per
// applicant, at most MaxOpen open applications at once, and a review window of at most
// MaxHoldBlocks. The treasury still enforces the team's item and period caps, other
// teams' earmarks and the reserve floor. Applying expires overdue applications first,
// so a stale hold never blocks the next applicant.
package open_grants

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
)

const (
	treasuryPath = "gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v6"
	maxReviewers = 7
	maxOpenLimit = 50
	recentLimit  = 10
)

// Committee is a lane's reviewers, quorum and anti-spam limits.
type Committee struct {
	Lane          string
	Reviewers     []address
	Quorum        int
	MaxOpen       int
	MaxHoldBlocks int64
}

type application struct {
	digest    string
	applicant address
	votes     []string // per reviewer seat: "", approved or rejected
	voters    []address
	amounts   []int64 // what each approving seat agreed to pay
	reasons   []string
}

type laneConfig struct {
	committee    Committee
	applications *avl.Tree // zero-padded item ID -> *application
	openBy       *avl.Tree // applicant -> their latest item ID
	open         []int64   // item IDs that were open when last refreshed
}

// ApplicationView is an application, its votes and its treasury reservation.
type ApplicationView struct {
	Pruned      bool
	Evidence    string
	Applicant   address
	Votes       []string
	Voters      []address
	Amounts     []int64
	Reasons     []string
	Reservation treasury.ReservationView
}

type ballot struct {
	decision string
	full     bool
	amount   int64
	reason   string
}

var (
	realmPath = unsafe.CurrentRealm().PkgPath()
	lanes     = avl.NewTree()
)

func PolicyPath() string {
	return realmPath
}

// Configure binds a draft or active fund's open grants lane to this realm. reviewersCSV
// lists 1 to 7 distinct reviewers; maxOpen bounds concurrent open applications and
// maxHoldBlocks the longest review window an applicant may ask for.
func Configure(cur realm, programID int64, lane string, reviewersCSV string, quorum, maxOpen int, maxHoldBlocks int64) {
	program := treasury.GetProgram(programID)
	if callerAddress(cur) != program.Sponsor {
		panic("only the program sponsor can configure open grants")
	}
	parts := strings.SplitN(reviewersCSV, ",", maxReviewers+1)
	if strings.TrimSpace(reviewersCSV) == "" || len(parts) > maxReviewers || quorum < 1 || quorum > len(parts) {
		panic("open grants needs 1 to 7 reviewers and a quorum of 1 to the reviewer count")
	}
	if maxOpen < 1 || maxOpen > maxOpenLimit {
		panic("max open applications must be 1 to 50")
	}
	if maxHoldBlocks < 1 || maxHoldBlocks > program.MaxHoldBlocks {
		panic("review window must be 1 block to the fund's max hold")
	}
	reviewers := make([]address, len(parts))
	for i, part := range parts {
		reviewers[i] = address(strings.TrimSpace(part))
	}
	requireReviewers(reviewers)
	treasury.RegisterPolicy(cross(cur), programID, lane)
	lanes.Set(budget.PolicyLaneKey(programID, lane), &laneConfig{
		committee: Committee{Lane: lane, Reviewers: reviewers, Quorum: quorum, MaxOpen: maxOpen, MaxHoldBlocks: maxHoldBlocks},
		applications: avl.NewTree(),
		openBy:       avl.NewTree(),
	})
	chain.Emit("OpenGrantsConfigured", "program", number(programID), "lane", lane,
		"reviewers", strconv.Itoa(len(reviewers)), "quorum", strconv.Itoa(quorum),
		"max_open", strconv.Itoa(maxOpen), "max_hold", number(maxHoldBlocks))
}

// Apply asks the fund for amount, paid to the caller if the committee approves it within
// holdBlocks. proofDigest is the SHA-256 of the salted proposal; anyone holding the
// proposal and salt can check it against the evidence commitment.
func Apply(cur realm, programID int64, lane string, amount, holdBlocks int64, proofDigest, memo string) (int64, int64) {
	applicant := callerAddress(cur)
	p := mustLane(programID, lane)
	if p.applications == nil {
		panic("application records were pruned")
	}
	p.refreshOpen(cur, programID, lane)
	if id, ok := p.openBy.Get(string(applicant)).(int64); ok && isOpen(programID, lane, id) {
		panic("you already have an open application in this lane")
	}
	if len(p.open) >= p.committee.MaxOpen {
		panic("this lane already has the maximum number of open applications")
	}
	budget.RequirePositive(holdBlocks)
	if holdBlocks > p.committee.MaxHoldBlocks {
		panic("hold exceeds this lane's review window")
	}
	seats := len(p.committee.Reviewers)
	item := &application{
		applicant: applicant,
		votes:     make([]string, seats),
		voters:    make([]address, seats),
		amounts:   make([]int64, seats),
		reasons:   make([]string, seats),
	}
	if item.deadlocked(p.committee) {
		panic("applicant leaves too few eligible reviewers for quorum")
	}
	budget.RequireDigest(proofDigest)
	deadline := budget.Add(runtime.ChainHeight(), holdBlocks)
	itemID, available := treasury.Reserve(cross(cur), programID, lane, applicant, amount, deadline, memo)
	item.digest = budget.EvidenceCommitment(programID, lane, itemID, proofDigest)
	p.applications.Set(itemKey(itemID), item)
	p.openBy.Set(string(applicant), itemID)
	p.open = append(p.open, itemID)
	chain.Emit("GrantApplied", "program", number(programID), "lane", lane, "item", number(itemID),
		"applicant", string(applicant), "amount", number(amount), "deadline", number(deadline), "evidence", item.digest)
	return itemID, available
}

// Approve is a reviewer's vote to grant the full request.
func Approve(cur realm, programID int64, lane string, itemID int64, evidence string) string {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	return p.vote(cur, caller, programID, lane, itemID, evidence,
		ballot{decision: treasury.Approved, full: true})
}

// ApprovePartial is a reviewer's vote to grant amount, which may be less than the
// request; a smaller amount needs a reason. Once approvals reach quorum, the grant is
// the smallest amount an approving reviewer agreed to.
func ApprovePartial(cur realm, programID int64, lane string, itemID int64, evidence string, amount int64, reason string) string {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	return p.vote(cur, caller, programID, lane, itemID, evidence,
		ballot{decision: treasury.Approved, amount: amount, reason: reason})
}

// Reject is a reviewer's vote to turn the application down, with an optional reason.
func Reject(cur realm, programID int64, lane string, itemID int64, evidence, reason string) string {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	return p.vote(cur, caller, programID, lane, itemID, evidence,
		ballot{decision: treasury.Rejected, reason: reason})
}

// vote records one reviewer's ballot and settles the application once a decision reaches
// quorum. Callers bind mustLane's result to a variable before calling it: on Onyx, a realm
// that calls a method taking cur directly on a call result was never enabled by the package
// approver (found by bisecting with probe packages during the release 6 deploy).
func (p *laneConfig) vote(cur realm, caller address, programID int64, lane string, itemID int64, evidence string, b ballot) string {
	index := p.reviewerIndex(caller)
	item := p.mustApplication(itemID)
	reservation := openReservation(programID, lane, itemID)
	if item.digest != evidence {
		panic("application evidence does not match")
	}
	if item.deadlocked(p.committee) {
		releaseDeadlock(cur, programID, lane, itemID)
		return treasury.Rejected
	}
	if caller == item.applicant {
		panic("reviewers cannot review their own application")
	}
	if item.voted(caller) {
		panic("reviewer already voted")
	}
	if item.votes[index] != "" {
		panic("reviewer seat already voted on this application")
	}
	budget.RequireMemo(b.reason)
	if b.decision == treasury.Approved {
		if b.full {
			b.amount = reservation.Amount
		}
		if b.amount <= 0 || b.amount > reservation.Amount {
			panic("approved amount must be positive and at most the requested amount")
		}
		if b.amount < reservation.Amount && strings.TrimSpace(b.reason) == "" {
			panic("a partial approval needs a reason")
		}
	}
	item.votes[index], item.voters[index] = b.decision, caller
	item.amounts[index], item.reasons[index] = b.amount, b.reason
	chain.Emit("GrantVote", "program", number(programID), "lane", lane, "item", number(itemID),
		"reviewer", string(caller), "decision", b.decision, "amount", number(b.amount),
		"reason", b.reason, "evidence", evidence)
	approvals, rejections, remaining := item.tally(p.committee.Reviewers)
	switch {
	case approvals >= p.committee.Quorum:
		granted, note := item.grant()
		if granted == reservation.Amount {
			treasury.Approve(cross(cur), programID, lane, itemID)
		} else {
			treasury.ApprovePartial(cross(cur), programID, lane, itemID, granted, note)
		}
		chain.Emit("GrantDecided", "program", number(programID), "lane", lane, "item", number(itemID),
			"decision", treasury.Approved, "amount", number(granted), "requested", number(reservation.Amount))
		return treasury.Approved
	case rejections >= p.committee.Quorum:
		treasury.Reject(cross(cur), programID, lane, itemID)
		chain.Emit("GrantDecided", "program", number(programID), "lane", lane, "item", number(itemID),
			"decision", treasury.Rejected, "amount", "0", "requested", number(reservation.Amount))
		return treasury.Rejected
	case approvals+remaining < p.committee.Quorum && rejections+remaining < p.committee.Quorum:
		releaseDeadlock(cur, programID, lane, itemID)
		return treasury.Rejected
	}
	return treasury.Reserved
}

// ResolveDeadlock releases an open application when neither decision can reach quorum.
// Anyone may call it.
func ResolveDeadlock(cur realm, programID int64, lane string, itemID int64) {
	callerAddress(cur)
	p := mustLane(programID, lane)
	item := p.mustApplication(itemID)
	openReservation(programID, lane, itemID)
	if !item.deadlocked(p.committee) {
		panic("application can still reach quorum")
	}
	releaseDeadlock(cur, programID, lane, itemID)
}

func releaseDeadlock(cur realm, programID int64, lane string, itemID int64) {
	treasury.Reject(cross(cur), programID, lane, itemID)
	chain.Emit("GrantDeadlocked", "program", number(programID), "lane", lane, "item", number(itemID))
}

// CancelApplication withdraws the caller's own application before any reviewer votes.
func CancelApplication(cur realm, programID int64, lane string, itemID int64) {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	item := p.mustApplication(itemID)
	if caller != item.applicant {
		panic("only the applicant can cancel")
	}
	if item.hasVotes() {
		panic("application can only be canceled before a vote")
	}
	treasury.Cancel(cross(cur), programID, lane, itemID)
	chain.Emit("GrantCanceled", "program", number(programID), "lane", lane, "item", number(itemID))
}

// RotateReviewer replaces one reviewer seat. Votes already cast stay with their signer.
func RotateReviewer(cur realm, programID int64, lane string, index int, newReviewer address) {
	if callerAddress(cur) != treasury.GetProgram(programID).Sponsor {
		panic("only the program sponsor can rotate reviewers")
	}
	p := mustLane(programID, lane)
	if index < 0 || index >= len(p.committee.Reviewers) {
		panic("reviewer index is out of range")
	}
	reviewers := append([]address(nil), p.committee.Reviewers...)
	old := reviewers[index]
	reviewers[index] = newReviewer
	requireReviewers(reviewers)
	p.committee.Reviewers = reviewers
	chain.Emit("ReviewerRotated", "program", number(programID), "lane", lane,
		"index", strconv.Itoa(index), "old_reviewer", string(old), "reviewer", string(newReviewer))
}

// PruneClosed deletes a closed lane's application records to reclaim storage.
func PruneClosed(cur realm, programID int64, lane string) int64 {
	caller := callerAddress(cur)
	program := treasury.GetProgram(programID)
	if caller != program.Sponsor {
		panic("only the program sponsor can prune open grants")
	}
	p := mustLane(programID, lane)
	if program.Status != treasury.Closed || program.UnpaidClaims != 0 ||
		program.ActiveReservations != 0 || p.applications == nil {
		panic("pruning requires an unpruned closed lane with no unpaid claims or pending reservations")
	}
	count := int64(p.applications.Size())
	p.applications, p.openBy, p.open = nil, nil, nil
	chain.Emit("OpenGrantsPruned", "program", number(programID), "lane", lane, "items", number(count))
	return count
}

func GetCommittee(programID int64, lane string) Committee {
	committee := mustLane(programID, lane).committee
	committee.Reviewers = append([]address(nil), committee.Reviewers...)
	return committee
}

func GetApplication(programID int64, lane string, itemID int64) ApplicationView {
	p := mustLane(programID, lane)
	if p.applications == nil || treasury.GetProgram(programID).Pruned {
		return ApplicationView{Pruned: true}
	}
	item := p.mustApplication(itemID)
	return ApplicationView{
		Evidence:    item.digest,
		Applicant:   item.applicant,
		Votes:       append([]string(nil), item.votes...),
		Voters:      append([]address(nil), item.voters...),
		Amounts:     append([]int64(nil), item.amounts...),
		Reasons:     append([]string(nil), item.reasons...),
		Reservation: treasury.GetReservation(programID, lane, itemID),
	}
}

// OpenApplications lists the lane's applications still waiting for a decision.
func OpenApplications(programID int64, lane string) []int64 {
	p := mustLane(programID, lane)
	if p.applications == nil || treasury.GetProgram(programID).Pruned {
		return nil
	}
	var open []int64
	for _, id := range p.open {
		if isOpen(programID, lane, id) {
			open = append(open, id)
		}
	}
	return open
}

// OpenApplicationOf returns the applicant's open application in the lane, or 0.
func OpenApplicationOf(programID int64, lane string, applicant address) int64 {
	p := mustLane(programID, lane)
	if p.openBy == nil || treasury.GetProgram(programID).Pruned {
		return 0
	}
	id, ok := p.openBy.Get(string(applicant)).(int64)
	if !ok || !isOpen(programID, lane, id) {
		return 0
	}
	return id
}

// refreshOpen forgets decided applications and expires overdue ones, releasing their hold.
func (p *laneConfig) refreshOpen(cur realm, programID int64, lane string) {
	var open []int64
	for _, id := range p.open {
		reservation := treasury.GetReservation(programID, lane, id)
		if reservation.Status != treasury.Reserved {
			continue
		}
		if reservation.ExpiredAtHeight {
			treasury.Expire(cross(cur), programID, lane, id)
			continue
		}
		open = append(open, id)
	}
	p.open = open
}

func isOpen(programID int64, lane string, itemID int64) bool {
	reservation := treasury.GetReservation(programID, lane, itemID)
	return reservation.Status == treasury.Reserved && !reservation.ExpiredAtHeight
}

func openReservation(programID int64, lane string, itemID int64) treasury.ReservationView {
	reservation := treasury.GetReservation(programID, lane, itemID)
	if reservation.Status != treasury.Reserved || reservation.ExpiredAtHeight {
		panic("application is no longer open for review")
	}
	return reservation
}

func Render(path string) string {
	program, names, itemID := treasury.PolicyRenderRoute(path, realmPath)
	if len(names) == 0 {
		return renderHome()
	}
	if len(names) > 1 {
		return "# Open grants · Fund " + number(program.ID) + "\n\n" + budget.PolicyLaneLinks(realmPath, program.ID, names)
	}
	p := mustLane(program.ID, names[0])
	if itemID == 0 {
		return p.renderLane(program)
	}
	return p.renderApplication(program, itemID)
}

func renderHome() string {
	var page strings.Builder
	page.WriteString("# Open grants\n\nAnyone on Gno.land can apply for a micro-grant paid to their own address. " +
		"A review committee approves in full or in part, or rejects, and nobody reviews their own application. " +
		"The treasury still enforces the team's caps, other teams' earmarks and the reserve floor.\n\n")
	if lanes.Size() == 0 {
		page.WriteString("No fund has an open grants team yet.\n")
		return page.String()
	}
	page.WriteString("## Open grants teams\n\n")
	lanes.Iterate("", "", func(key string, value any) bool {
		config := value.(*laneConfig)
		id := strings.SplitN(key, "/", 2)[0]
		page.WriteString("- [Fund " + id + " · " + budget.MarkdownText(config.committee.Lane) + "](" + localURL(":"+key) + ")\n")
		return false
	})
	return page.String()
}

func (p *laneConfig) renderLane(program treasury.ProgramView) string {
	id, lane, c := program.ID, p.committee.Lane, p.committee
	tx := txlink.Realm(realmPath)
	args := []string{"programID", number(id), "lane", lane}
	open := OpenApplications(id, lane)
	var page strings.Builder
	page.WriteString("# Open grants · " + budget.MarkdownText(program.Title) + "\n\n[Fund " + number(id) + " in the treasury](" +
		treasuryURL(":"+number(id)) + ")\n\n**Team** " + budget.MarkdownText(lane) +
		" · **Quorum** " + strconv.Itoa(c.Quorum) + " of " + strconv.Itoa(len(c.Reviewers)) +
		" reviewers · **Open** " + strconv.Itoa(len(open)) + " of " + strconv.Itoa(c.MaxOpen) +
		" · **Review window** up to " + budget.FormatInt(c.MaxHoldBlocks) + " blocks\n\n" +
		"Anyone can apply for a grant paid to their own address, one open application at a time. " +
		"The committee approves in full or in part, or rejects; nobody reviews their own application.\n\n" +
		"| Role | Address |\n| --- | --- |\n")
	for i, reviewer := range c.Reviewers {
		page.WriteString("| Reviewer " + strconv.Itoa(i+1) + " | " + string(reviewer) + " |\n")
	}
	page.WriteString("\n")
	if program.Status == treasury.Active {
		page.WriteString("[Apply for a grant](" + tx.Call("Apply", args...) + ") · ")
	}
	page.WriteString("[Rotate a reviewer](" + tx.Call("RotateReviewer", args...) + ")")
	if program.Status == treasury.Closed && program.UnpaidClaims == 0 && p.applications != nil {
		page.WriteString(" · [Prune applications](" + tx.Call("PruneClosed", args...) + ")")
	}
	page.WriteString("\n")
	if program.Pruned || p.applications == nil {
		return page.String() + "\nApplication records were pruned.\n"
	}
	if len(open) > 0 {
		page.WriteString("\n## Waiting for review\n\n| Application | Applicant | Amount | Review ends at block | Votes |\n| --- | --- | --- | --- | --- |\n")
		for _, itemID := range open {
			item := p.mustApplication(itemID)
			reservation := treasury.GetReservation(id, lane, itemID)
			page.WriteString("| [#" + number(itemID) + "](" + localURL(":"+number(id)+"/"+lane+"/"+number(itemID)) + ") | " +
				string(item.applicant) + " | " + budget.MarkdownText(program.FormatAmount(reservation.Amount)) + " | " +
				budget.FormatInt(reservation.Deadline) + " | " + strconv.Itoa(item.voteCount()) + " of " + strconv.Itoa(c.Quorum) + " needed |\n")
		}
	}
	if p.applications.Size() > 0 {
		page.WriteString("\n## Recent applications\n\n| Application | Applicant | Status | Requested | Granted |\n| --- | --- | --- | --- | --- |\n")
		p.applications.ReverseIterateByOffset(0, recentLimit, func(key string, value any) bool {
			item := value.(*application)
			itemID, _ := strconv.ParseInt(key, 10, 64)
			reservation := treasury.GetReservation(id, lane, itemID)
			granted := "—"
			if reservation.Status == treasury.Approved {
				granted = budget.MarkdownText(program.FormatAmount(reservation.Amount))
			}
			page.WriteString("| [#" + number(itemID) + "](" + localURL(":"+number(id)+"/"+lane+"/"+number(itemID)) + ") | " +
				string(item.applicant) + " | " + statusLabel(reservation) + " | " +
				budget.MarkdownText(program.FormatAmount(reservation.Requested)) + " | " + granted + " |\n")
			return false
		})
	}
	return page.String()
}

func (p *laneConfig) renderApplication(program treasury.ProgramView, itemID int64) string {
	id, lane, c := program.ID, p.committee.Lane, p.committee
	back := "[Back to the team](" + localURL(":"+number(id)+"/"+lane) + ")"
	if program.Pruned || p.applications == nil {
		return "# Open grants\n\nApplication records were pruned. " + back
	}
	item := p.application(itemID)
	if item == nil {
		return "# Open grants\n\nApplication not found. " + back
	}
	view := GetApplication(id, lane, itemID)
	reservation := view.Reservation
	var page strings.Builder
	page.WriteString("# Grant application " + number(itemID) + "\n\n" + back + " · [Item in the treasury](" +
		treasuryURL(":"+number(id)+"/"+lane+"/"+number(itemID)) + ")\n\n**Status** " + statusLabel(reservation) +
		" · **Requested** " + budget.MarkdownText(program.FormatAmount(reservation.Requested)))
	if reservation.Status == treasury.Approved {
		page.WriteString(" · **Granted** " + budget.MarkdownText(program.FormatAmount(reservation.Amount)))
	}
	page.WriteString("\n\n**Applicant** " + string(view.Applicant) + "\n\n**Memo** " + budget.MarkdownText(reservation.Memo) +
		"\n\n**Evidence** `" + view.Evidence + "`\n\n**Review ends at block** " + budget.FormatInt(reservation.Deadline) + "\n")
	if reservation.Note != "" {
		page.WriteString("\n**Partial approval** " + budget.MarkdownText(reservation.Note) + "\n")
	}
	page.WriteString("\n| Reviewer seat | Current address | Vote | Amount | Reason | Signed by |\n| --- | --- | --- | --- | --- | --- |\n")
	for i, reviewer := range c.Reviewers {
		vote, amount, signer := view.Votes[i], "—", string(view.Voters[i])
		switch {
		case vote == treasury.Approved:
			vote, amount = "Approve", budget.MarkdownText(program.FormatAmount(view.Amounts[i]))
		case vote == treasury.Rejected:
			vote = "Reject"
		case reviewer == view.Applicant:
			vote = "Applicant · ineligible"
		case item.voted(reviewer):
			vote = "Already voted"
		default:
			vote = "—"
		}
		if signer == "" {
			signer = "—"
		}
		reason := "—"
		if view.Reasons[i] != "" {
			reason = budget.MarkdownText(view.Reasons[i])
		}
		page.WriteString("| " + strconv.Itoa(i+1) + " | " + string(reviewer) + " | " + vote + " | " + amount + " | " + reason + " | " + signer + " |\n")
	}
	switch {
	case reservation.Status == treasury.Approved && !reservation.Paid:
		page.WriteString("\nThe applicant collects the grant from the treasury: [Collect](" +
			txlink.Realm(treasuryPath).Call("Withdraw", "programID", number(id), "lane", lane, "itemID", number(itemID)) + ")\n")
	case reservation.Status != treasury.Reserved:
	case reservation.ExpiredAtHeight:
		page.WriteString("\nThe review window has ended. Anyone can release the hold: [Expire](" +
			txlink.Realm(treasuryPath).Call("Expire", "programID", number(id), "lane", lane, "itemID", number(itemID)) + ")\n")
	case item.deadlocked(c):
		page.WriteString("\nNeither decision can reach quorum any more. Anyone can release the hold: [Resolve deadlock](" +
			txlink.Realm(realmPath).Call("ResolveDeadlock", "programID", number(id), "lane", lane, "itemID", number(itemID)) + ")\n")
	default:
		tx := txlink.Realm(realmPath)
		args := []string{"programID", number(id), "lane", lane, "itemID", number(itemID), "evidence", view.Evidence}
		page.WriteString("\nReviewers: [Approve](" + tx.Call("Approve", args...) + ") · [Approve a smaller amount](" +
			tx.Call("ApprovePartial", args...) + ") · [Reject](" + tx.Call("Reject", args...) + ")\n")
		if !item.hasVotes() {
			page.WriteString("\nApplicant: [Cancel application](" +
				tx.Call("CancelApplication", "programID", number(id), "lane", lane, "itemID", number(itemID)) + ")\n")
		}
	}
	return page.String()
}

func statusLabel(reservation treasury.ReservationView) string {
	switch {
	case reservation.Status == treasury.Reserved && reservation.ExpiredAtHeight:
		return "review window ended"
	case reservation.Status == treasury.Reserved:
		return "waiting for review"
	case reservation.Status == treasury.Approved && reservation.Paid:
		return "approved · paid"
	case reservation.Status == treasury.Approved && reservation.Amount < reservation.Requested:
		return "approved in part"
	default:
		return reservation.Status
	}
}

func requireReviewers(reviewers []address) {
	for i, reviewer := range reviewers {
		budget.RequireAddress(reviewer)
		for _, previous := range reviewers[:i] {
			if reviewer == previous {
				panic("reviewers must be distinct")
			}
		}
	}
}

func (item *application) hasVotes() bool {
	return item.voteCount() > 0
}

func (item *application) voteCount() int {
	count := 0
	for _, vote := range item.votes {
		if vote != "" {
			count++
		}
	}
	return count
}

func (item *application) voted(caller address) bool {
	for _, voter := range item.voters {
		if voter == caller {
			return true
		}
	}
	return false
}

// tally counts votes by seat. A vote belongs to its signer and keeps its seat even if
// the seat's reviewer is rotated; an empty seat counts as remaining only if its current
// reviewer is eligible and has not already voted from another seat.
func (item *application) tally(reviewers []address) (approvals, rejections, remaining int) {
	for i, vote := range item.votes {
		switch vote {
		case treasury.Approved:
			approvals++
		case treasury.Rejected:
			rejections++
		default:
			if reviewers[i] != item.applicant && !item.voted(reviewers[i]) {
				remaining++
			}
		}
	}
	return
}

func (item *application) deadlocked(committee Committee) bool {
	approvals, rejections, remaining := item.tally(committee.Reviewers)
	return approvals+remaining < committee.Quorum && rejections+remaining < committee.Quorum
}

// grant is the smallest amount an approving reviewer agreed to, with that reviewer's reason.
func (item *application) grant() (int64, string) {
	granted, note := int64(-1), ""
	for i, vote := range item.votes {
		if vote == treasury.Approved && (granted < 0 || item.amounts[i] < granted) {
			granted, note = item.amounts[i], item.reasons[i]
		}
	}
	return granted, note
}

func mustLane(programID int64, lane string) *laneConfig {
	p, _ := lanes.Get(budget.PolicyLaneKey(programID, lane)).(*laneConfig)
	if p == nil {
		panic("open grants lane is not configured")
	}
	return p
}

func (p *laneConfig) application(itemID int64) *application {
	if p.applications == nil || itemID <= 0 {
		return nil
	}
	item, _ := p.applications.Get(itemKey(itemID)).(*application)
	return item
}

func (p *laneConfig) mustApplication(itemID int64) *application {
	item := p.application(itemID)
	if item == nil {
		panic("application not found")
	}
	return item
}

func (p *laneConfig) reviewerIndex(caller address) int {
	for i, reviewer := range p.committee.Reviewers {
		if reviewer == caller {
			return i
		}
	}
	panic("only a committee reviewer can vote")
}

func callerAddress(cur realm) address {
	if !cur.IsCurrent() || cur.PkgPath() != realmPath {
		panic("invalid open grants context")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected attached coins")
	}
	return cur.Previous().Address()
}

func itemKey(id int64) string {
	const zeros = "0000000000000000000"
	digits := number(id)
	return zeros[len(digits):] + digits
}

func localURL(rest string) string {
	return strings.TrimPrefix(realmPath, "gno.land") + rest
}

func treasuryURL(rest string) string {
	return strings.TrimPrefix(treasuryPath, "gno.land") + rest
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}
