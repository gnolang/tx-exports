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
package ogvb

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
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
	return mustLane(programID, lane).vote(cur, caller, programID, lane, itemID, evidence,
		ballot{decision: treasury.Approved, full: true})
}

// ApprovePartial is a reviewer's vote to grant amount, which may be less than the
// request; a smaller amount needs a reason. Once approvals reach quorum, the grant is
// the smallest amount an approving reviewer agreed to.
func ApprovePartial(cur realm, programID int64, lane string, itemID int64, evidence string, amount int64, reason string) string {
	caller := callerAddress(cur)
	return mustLane(programID, lane).vote(cur, caller, programID, lane, itemID, evidence,
		ballot{decision: treasury.Approved, amount: amount, reason: reason})
}

// Reject is a reviewer's vote to turn the application down, with an optional reason.
func Reject(cur realm, programID int64, lane string, itemID int64, evidence, reason string) string {
	caller := callerAddress(cur)
	return mustLane(programID, lane).vote(cur, caller, programID, lane, itemID, evidence,
		ballot{decision: treasury.Rejected, reason: reason})
}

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
	var page strings.Builder
	lanes.Iterate("", "", func(key string, value any) bool {
		page.WriteString(key)
		return false
	})
	return page.String()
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
