// Package escalation implements a three-tier approval matrix with period exposure anti-splitting.
package escalation

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/treasury/v5"
)

type Roles struct {
	Lane           string
	Requester      address
	PettyApprover  address
	FinanceOfficer address
	Reviewers      []address // 2..7, distinct
	Quorum         int       // 2..len(Reviewers)
}

type Limits struct {
	PettyLimit      int64
	StandardLimit   int64
	PendingPetty    int64 // queued change, 0 if none
	PendingStandard int64
	PendingETA      int64
}

type RequestView struct {
	Pruned         bool
	Evidence       string
	Tier           int
	Exposure       int64
	FinanceVote    string // "", "approved", "rejected"
	ApprovedAmount int64  // set by a partial decision, else 0
	Reason         string
	Votes          []string
	Voters         []address
	Reservation    treasury.ReservationView
}

type request struct {
	digest          string
	tier            int
	exposure        int64
	period          int64
	recipient       address
	submittedBy     address
	requestedAmount int64
	financeVote     string
	financeVoter    address
	approvedAmount  int64
	reason          string
	votes           []string
	voters          []address
}

type laneConfig struct {
	roles     Roles
	limits    Limits
	pendingBy address
	requests  *avl.Tree // itemID -> *request
	filed     *avl.Tree // "<period>/<recipient>" -> int64
}

var (
	realmPath = unsafe.CurrentRealm().PkgPath()
	lanes     = avl.NewTree()
)

func PolicyPath() string {
	return realmPath
}

func Configure(cur realm, programID int64, lane string, requester, pettyApprover, financeOfficer address, reviewersCSV string, quorum int, pettyLimit, standardLimit int64) {
	if callerAddress(cur) != treasury.GetProgram(programID).Sponsor {
		panic("only the program sponsor can configure escalation")
	}
	requireLimits(pettyLimit, standardLimit)
	reviewers := parseReviewers(reviewersCSV, quorum)
	roles := Roles{
		Lane: lane, Requester: requester, PettyApprover: pettyApprover,
		FinanceOfficer: financeOfficer, Reviewers: reviewers, Quorum: quorum,
	}
	requireRoles(roles)
	treasury.RegisterPolicy(cross(cur), programID, lane)
	lanes.Set(budget.PolicyLaneKey(programID, lane), &laneConfig{
		roles:    roles,
		limits:   Limits{PettyLimit: pettyLimit, StandardLimit: standardLimit},
		requests: avl.NewTree(),
		filed:    avl.NewTree(),
	})
	chain.Emit("EscalationConfigured", "program", number(programID), "lane", lane,
		"requester", string(requester), "petty_approver", string(pettyApprover),
		"finance", string(financeOfficer), "quorum", strconv.Itoa(quorum),
		"petty_limit", number(pettyLimit), "standard_limit", number(standardLimit))
}

func Submit(cur realm, programID int64, lane string, recipient address, amount, holdBlocks int64, proofDigest, memo string) (int64, int64) {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	if caller != p.roles.Requester {
		panic("only the escalation requester can submit")
	}
	budget.RequireAddress(recipient)
	budget.RequirePositive(amount)
	budget.RequireDigest(proofDigest)
	budget.RequirePositive(holdBlocks)

	program := treasury.GetProgram(programID)
	period := program.CurrentPeriod
	prior := p.filedAmount(period, recipient)
	exposure := budget.Add(prior, amount)
	tier := tierForExposure(exposure, p.limits)

	var item *request
	switch tier {
	case 1:
		if recipient == p.roles.PettyApprover {
			panic("petty approver cannot be the recipient")
		}
		item = &request{submittedBy: caller}
	case 2:
		if recipient == p.roles.FinanceOfficer {
			panic("finance officer cannot be the recipient")
		}
		item = &request{submittedBy: caller}
	default:
		if recipient == p.roles.FinanceOfficer {
			panic("finance officer cannot be the recipient")
		}
		item = &request{
			submittedBy: caller,
			votes:       make([]string, len(p.roles.Reviewers)),
			voters:      make([]address, len(p.roles.Reviewers)),
		}
		if item.deadlocked(p.roles, recipient) {
			panic("request recipient leaves too few eligible reviewers for quorum")
		}
	}

	deadline := budget.Add(runtime.ChainHeight(), holdBlocks)
	itemID, available := treasury.Reserve(cross(cur), programID, lane, recipient, amount, deadline, memo)
	evidence := budget.EvidenceCommitment(programID, lane, itemID, proofDigest)
	item.digest = evidence
	item.tier = tier
	item.exposure = exposure
	item.period = period
	item.recipient = recipient
	item.requestedAmount = amount
	p.requests.Set(number(itemID), item)
	p.addFiled(period, recipient, amount)
	chain.Emit("RequestSubmitted", "program", number(programID), "lane", lane, "item", number(itemID),
		"tier", strconv.Itoa(tier), "exposure", number(exposure), "evidence", evidence)
	return itemID, available
}

func Review(cur realm, programID int64, lane string, itemID int64, evidence string, approve bool) string {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	item := p.mustRequest(itemID)
	reservation := openReservation(programID, lane, itemID)
	if item.digest != evidence {
		panic("request evidence does not match")
	}

	switch item.tier {
	case 1:
		if caller != p.roles.PettyApprover {
			panic("only the petty approver can decide tier 1 requests")
		}
		if caller == reservation.Recipient {
			panic("recipient cannot review their own request")
		}
		if caller == item.submittedBy {
			panic("requester cannot review their own request")
		}
		return p.decideImmediate(cur, programID, lane, itemID, item, caller, evidence, approve, false)
	case 2:
		if caller != p.roles.FinanceOfficer {
			panic("only the finance officer can decide tier 2 requests")
		}
		if caller == reservation.Recipient {
			panic("recipient cannot review their own request")
		}
		if caller == item.submittedBy {
			panic("requester cannot review their own request")
		}
		return p.decideImmediate(cur, programID, lane, itemID, item, caller, evidence, approve, true)
	default:
		if item.deadlocked(p.roles, reservation.Recipient) {
			p.releaseDeadlock(cur, programID, lane, itemID, item)
			return treasury.Rejected
		}
		if caller == p.roles.FinanceOfficer {
			if caller == reservation.Recipient {
				panic("recipient cannot review their own request")
			}
			if caller == item.submittedBy {
				panic("requester cannot review their own request")
			}
			if item.financeVote != "" {
				panic("finance officer already voted")
			}
			if item.voted(caller) {
				panic("actor already voted on this request")
			}
			if !approve {
				item.financeVote = treasury.Rejected
				item.financeVoter = caller
				treasury.Reject(cross(cur), programID, lane, itemID)
				p.removeFiled(item.period, item.recipient, item.requestedAmount)
				chain.Emit("RequestReviewed", "program", number(programID), "lane", lane, "item", number(itemID),
					"actor", string(caller), "decision", treasury.Rejected, "evidence", evidence)
				return treasury.Rejected
			}
			item.financeVote = treasury.Approved
			item.financeVoter = caller
			chain.Emit("RequestReviewed", "program", number(programID), "lane", lane, "item", number(itemID),
				"actor", string(caller), "decision", treasury.Approved, "evidence", evidence)
			approvals, _, _ := item.tally(p.roles.Reviewers, reservation.Recipient)
			if approvals >= p.roles.Quorum {
				p.finalizeTier3Approval(cur, programID, lane, itemID, item)
				return treasury.Approved
			}
			return treasury.Reserved
		}
		idx := p.reviewerIndex(caller)
		if idx < 0 {
			panic("only the finance officer or a registered reviewer can review tier 3 requests")
		}
		if caller == reservation.Recipient {
			panic("recipient cannot review their own request")
		}
		if caller == item.submittedBy {
			panic("requester cannot review their own request")
		}
		if item.voted(caller) {
			panic("reviewer already voted")
		}
		if idx < len(item.votes) && item.votes[idx] != "" {
			panic("reviewer seat already voted on this request")
		}
		vote := treasury.Rejected
		if approve {
			vote = treasury.Approved
		}
		item.recordSeatVote(idx, vote, caller)
		chain.Emit("RequestReviewed", "program", number(programID), "lane", lane, "item", number(itemID),
			"actor", string(caller), "decision", vote, "evidence", evidence)
		approvals, rejections, _ := item.tally(p.roles.Reviewers, reservation.Recipient)
		switch {
		case approvals >= p.roles.Quorum && item.financeVote == treasury.Approved:
			p.finalizeTier3Approval(cur, programID, lane, itemID, item)
			return treasury.Approved
		case rejections >= p.roles.Quorum:
			treasury.Reject(cross(cur), programID, lane, itemID)
			p.removeFiled(item.period, item.recipient, item.requestedAmount)
			return treasury.Rejected
		case item.deadlocked(p.roles, reservation.Recipient):
			p.releaseDeadlock(cur, programID, lane, itemID, item)
			return treasury.Rejected
		}
		return treasury.Reserved
	}
}

func ReviewPartial(cur realm, programID int64, lane string, itemID int64, evidence string, amount int64, reason string) string {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	item := p.mustRequest(itemID)
	reservation := openReservation(programID, lane, itemID)
	if item.digest != evidence {
		panic("request evidence does not match")
	}
	budget.RequirePositive(amount)
	if amount > reservation.Amount {
		panic("approved amount exceeds reserved amount")
	}
	budget.RequireMemo(reason)
	if amount < reservation.Amount && reason == "" {
		panic("partial approval requires a note")
	}

	switch item.tier {
	case 1:
		if caller != p.roles.PettyApprover {
			panic("only the petty approver can decide tier 1 requests")
		}
		if caller == reservation.Recipient {
			panic("recipient cannot review their own request")
		}
		if caller == item.submittedBy {
			panic("requester cannot review their own request")
		}
		treasury.ApprovePartial(cross(cur), programID, lane, itemID, amount, reason)
		item.approvedAmount = amount
		item.reason = reason
		chain.Emit("RequestReviewed", "program", number(programID), "lane", lane, "item", number(itemID),
			"actor", string(caller), "decision", treasury.Approved, "evidence", evidence,
			"amount", number(amount), "reason", reason)
		return treasury.Approved
	case 2:
		if caller != p.roles.FinanceOfficer {
			panic("only the finance officer can decide tier 2 requests")
		}
		if caller == reservation.Recipient {
			panic("recipient cannot review their own request")
		}
		if caller == item.submittedBy {
			panic("requester cannot review their own request")
		}
		treasury.ApprovePartial(cross(cur), programID, lane, itemID, amount, reason)
		item.financeVote = treasury.Approved
		item.financeVoter = caller
		item.approvedAmount = amount
		item.reason = reason
		chain.Emit("RequestReviewed", "program", number(programID), "lane", lane, "item", number(itemID),
			"actor", string(caller), "decision", treasury.Approved, "evidence", evidence,
			"amount", number(amount), "reason", reason)
		return treasury.Approved
	default:
		if caller != p.roles.FinanceOfficer {
			panic("only the finance officer can partially approve tier 3 requests")
		}
		if caller == reservation.Recipient {
			panic("recipient cannot review their own request")
		}
		if caller == item.submittedBy {
			panic("requester cannot review their own request")
		}
		if item.deadlocked(p.roles, reservation.Recipient) {
			p.releaseDeadlock(cur, programID, lane, itemID, item)
			return treasury.Rejected
		}
		if item.financeVote != "" {
			panic("finance officer already voted")
		}
		if item.voted(caller) {
			panic("actor already voted on this request")
		}
		item.financeVote = treasury.Approved
		item.financeVoter = caller
		item.approvedAmount = amount
		item.reason = reason
		chain.Emit("RequestReviewed", "program", number(programID), "lane", lane, "item", number(itemID),
			"actor", string(caller), "decision", treasury.Approved, "evidence", evidence,
			"amount", number(amount), "reason", reason)
		approvals, _, _ := item.tally(p.roles.Reviewers, reservation.Recipient)
		if approvals >= p.roles.Quorum {
			p.finalizeTier3Approval(cur, programID, lane, itemID, item)
			return treasury.Approved
		}
		return treasury.Reserved
	}
}

func (p *laneConfig) decideImmediate(cur realm, programID int64, lane string, itemID int64, item *request, caller address, evidence string, approve, recordFinance bool) string {
	decision := treasury.Rejected
	if approve {
		decision = treasury.Approved
		treasury.Approve(cross(cur), programID, lane, itemID)
	} else {
		treasury.Reject(cross(cur), programID, lane, itemID)
		p.removeFiled(item.period, item.recipient, item.requestedAmount)
	}
	if recordFinance {
		item.financeVote = decision
		item.financeVoter = caller
	}
	chain.Emit("RequestReviewed", "program", number(programID), "lane", lane, "item", number(itemID),
		"actor", string(caller), "decision", decision, "evidence", evidence)
	return decision
}

func (p *laneConfig) finalizeTier3Approval(cur realm, programID int64, lane string, itemID int64, item *request) {
	if item.approvedAmount > 0 {
		treasury.ApprovePartial(cross(cur), programID, lane, itemID, item.approvedAmount, item.reason)
		return
	}
	treasury.Approve(cross(cur), programID, lane, itemID)
}

func Cancel(cur realm, programID int64, lane string, itemID int64) {
	caller := callerAddress(cur)
	p := mustLane(programID, lane)
	if caller != p.roles.Requester {
		panic("only the escalation requester can cancel")
	}
	item := p.mustRequest(itemID)
	if item.hasVotes() {
		panic("request can only be canceled before a vote")
	}
	treasury.Cancel(cross(cur), programID, lane, itemID)
	p.removeFiled(item.period, item.recipient, item.requestedAmount)
}

func ResolveDeadlock(cur realm, programID int64, lane string, itemID int64) {
	callerAddress(cur)
	p := mustLane(programID, lane)
	item := p.mustRequest(itemID)
	if item.tier != 3 {
		panic("only tier 3 requests can deadlock")
	}
	if !item.deadlocked(p.roles, openReservation(programID, lane, itemID).Recipient) {
		panic("request can still reach quorum")
	}
	p.releaseDeadlock(cur, programID, lane, itemID, item)
}

func (p *laneConfig) releaseDeadlock(cur realm, programID int64, lane string, itemID int64, item *request) {
	treasury.Reject(cross(cur), programID, lane, itemID)
	p.removeFiled(item.period, item.recipient, item.requestedAmount)
	chain.Emit("RequestDeadlocked", "program", number(programID), "lane", lane, "item", number(itemID))
}

func RotateRoles(cur realm, programID int64, lane string, requester, pettyApprover, financeOfficer address, reviewersCSV string, quorum int) {
	if callerAddress(cur) != treasury.GetProgram(programID).Sponsor {
		panic("only the program sponsor can rotate escalation roles")
	}
	p := mustLane(programID, lane)
	reviewers := parseReviewers(reviewersCSV, quorum)
	if len(reviewers) != len(p.roles.Reviewers) || quorum != p.roles.Quorum {
		panic("rotation must keep the reviewer count and quorum")
	}
	roles := Roles{
		Lane: lane, Requester: requester, PettyApprover: pettyApprover,
		FinanceOfficer: financeOfficer, Reviewers: reviewers, Quorum: quorum,
	}
	requireRoles(roles)
	p.roles = roles
	chain.Emit("EscalationRolesRotated", "program", number(programID), "lane", lane,
		"requester", string(requester), "petty_approver", string(pettyApprover),
		"finance", string(financeOfficer), "quorum", strconv.Itoa(quorum))
}

func QueueLimits(cur realm, programID int64, lane string, pettyLimit, standardLimit int64) int64 {
	caller := callerAddress(cur)
	program := treasury.GetProgram(programID)
	if caller != program.Sponsor {
		panic("only the program sponsor can change escalation limits")
	}
	p := mustLane(programID, lane)
	requireLimits(pettyLimit, standardLimit)
	height := runtime.ChainHeight()
	if program.GovDelay == 0 {
		p.limits.PettyLimit, p.limits.StandardLimit = pettyLimit, standardLimit
		p.limits.PendingPetty, p.limits.PendingStandard, p.limits.PendingETA = 0, 0, 0
		p.pendingBy = ""
		chain.Emit("LimitsUpdated", "program", number(programID), "lane", lane,
			"petty_limit", number(pettyLimit), "standard_limit", number(standardLimit))
		return height
	}
	eta := budget.Add(height, program.GovDelay)
	p.limits.PendingPetty, p.limits.PendingStandard, p.limits.PendingETA = pettyLimit, standardLimit, eta
	p.pendingBy = caller
	chain.Emit("LimitsQueued", "program", number(programID), "lane", lane,
		"petty_limit", number(pettyLimit), "standard_limit", number(standardLimit), "eta", number(eta))
	return eta
}

func ExecuteLimits(cur realm, programID int64, lane string) {
	callerAddress(cur)
	p := mustLane(programID, lane)
	if p.limits.PendingETA == 0 {
		panic("no limits change is queued")
	}
	if treasury.GetProgram(programID).Sponsor != p.pendingBy {
		panic("pending limits were queued by a previous sponsor")
	}
	if runtime.ChainHeight() < p.limits.PendingETA {
		panic("limits change is timelocked until block " + number(p.limits.PendingETA))
	}
	p.limits.PettyLimit = p.limits.PendingPetty
	p.limits.StandardLimit = p.limits.PendingStandard
	p.limits.PendingPetty, p.limits.PendingStandard, p.limits.PendingETA = 0, 0, 0
	p.pendingBy = ""
	chain.Emit("LimitsUpdated", "program", number(programID), "lane", lane,
		"petty_limit", number(p.limits.PettyLimit), "standard_limit", number(p.limits.StandardLimit))
}

func CancelPendingLimits(cur realm, programID int64, lane string) {
	if callerAddress(cur) != treasury.GetProgram(programID).Sponsor {
		panic("only the program sponsor can cancel pending limits")
	}
	p := mustLane(programID, lane)
	if p.limits.PendingETA == 0 {
		panic("no limits change is queued")
	}
	p.limits.PendingPetty, p.limits.PendingStandard, p.limits.PendingETA = 0, 0, 0
	p.pendingBy = ""
	chain.Emit("LimitsCanceled", "program", number(programID), "lane", lane)
}

func GetRoles(programID int64, lane string) Roles {
	roles := mustLane(programID, lane).roles
	roles.Reviewers = append([]address(nil), roles.Reviewers...)
	return roles
}

func GetLimits(programID int64, lane string) Limits {
	return mustLane(programID, lane).limits
}

func GetRequest(programID int64, lane string, itemID int64) RequestView {
	p := mustLane(programID, lane)
	if p.requests == nil || treasury.GetProgram(programID).Pruned {
		return RequestView{Pruned: true}
	}
	item := p.mustRequest(itemID)
	return RequestView{
		Evidence:       item.digest,
		Tier:           item.tier,
		Exposure:       item.exposure,
		FinanceVote:    item.financeVote,
		ApprovedAmount: item.approvedAmount,
		Reason:         item.reason,
		Votes:          append([]string(nil), item.votes...),
		Voters:         append([]address(nil), item.voters...),
		Reservation:    treasury.GetReservation(programID, lane, itemID),
	}
}

func GetExposure(programID int64, lane string, recipient address) int64 {
	budget.RequireAddress(recipient)
	p := mustLane(programID, lane)
	return p.filedAmount(treasury.GetProgram(programID).CurrentPeriod, recipient)
}

func PruneClosed(cur realm, programID int64, lane string) int64 {
	caller := callerAddress(cur)
	program := treasury.GetProgram(programID)
	if caller != program.Sponsor {
		panic("only the program sponsor can prune escalation")
	}
	p := mustLane(programID, lane)
	if program.Status != treasury.Closed || program.UnpaidClaims != 0 ||
		program.ActiveReservations != 0 || p.requests == nil {
		panic("pruning requires an unpruned closed lane with no unpaid claims or pending reservations")
	}
	count := int64(p.requests.Size())
	p.requests = nil
	p.filed = nil
	chain.Emit("EscalationPruned", "program", number(programID), "lane", lane, "items", number(count))
	return count
}

func Render(path string) string {
	program, names, itemID := treasury.PolicyRenderRoute(path, realmPath)
	if len(names) == 0 {
		return "# Approval Matrix\n\nOpen a configured lane with `:programID/lane` or a request with `:programID/lane/itemID`."
	}
	if len(names) > 1 {
		return "# Approval Matrix lanes\n\n" + budget.PolicyLaneLinks(realmPath, program.ID, names)
	}
	id, lane := program.ID, names[0]
	p := mustLane(id, lane)
	tx := txlink.Realm(realmPath)
	args := []string{"programID", number(id), "lane", lane}
	if itemID == 0 {
		var page strings.Builder
		page.WriteString("# Approval Matrix · Program " + number(id) + "\n\n**Lane** " + budget.MarkdownText(p.roles.Lane) + "\n\n")
		page.WriteString("Anti-splitting rule: each request's tier is chosen by cumulative period exposure for the same recipient (earlier non-rejected, non-canceled requests plus the new amount).\n\n")
		page.WriteString("## Approval matrix\n\n| Tier | Period exposure | Approvers |\n| --- | --- | --- |\n")
		page.WriteString("| 1 · Petty | ≤ " + budget.MarkdownText(program.FormatAmount(p.limits.PettyLimit)) + " | Petty approver |\n")
		page.WriteString("| 2 · Standard | ≤ " + budget.MarkdownText(program.FormatAmount(p.limits.StandardLimit)) + " | Finance officer |\n")
		page.WriteString("| 3 · Major | > " + budget.MarkdownText(program.FormatAmount(p.limits.StandardLimit)) + " | Finance officer and " + strconv.Itoa(p.roles.Quorum) + " of " + strconv.Itoa(len(p.roles.Reviewers)) + " reviewers |\n")
		if p.limits.PendingETA > 0 {
			page.WriteString("\n**Pending limits** Petty ≤ " + budget.MarkdownText(program.FormatAmount(p.limits.PendingPetty)) +
				" · Standard ≤ " + budget.MarkdownText(program.FormatAmount(p.limits.PendingStandard)) +
				" · **Executable at block** " + number(p.limits.PendingETA) + " · " +
				"[Execute limits](" + tx.Call("ExecuteLimits", args...) + ") · [Cancel limits](" + tx.Call("CancelPendingLimits", args...) + ")\n")
		}
		page.WriteString("\n## Roles\n\n| Role | Address |\n| --- | --- |\n")
		page.WriteString("| Requester | " + string(p.roles.Requester) + " |\n")
		page.WriteString("| Petty approver | " + string(p.roles.PettyApprover) + " |\n")
		page.WriteString("| Finance officer | " + string(p.roles.FinanceOfficer) + " |\n")
		for i, reviewer := range p.roles.Reviewers {
			page.WriteString("| Reviewer " + strconv.Itoa(i+1) + " | " + string(reviewer) + " |\n")
		}
		page.WriteString("\n[Rotate roles](" + tx.Call("RotateRoles", args...) + ") · [Queue limits](" + tx.Call("QueueLimits", args...) + ")")
		if program.Status == treasury.Active {
			page.WriteString(" · [Submit request](" + tx.Call("Submit", args...) + ")")
		}
		if program.Status == treasury.Closed && program.UnpaidClaims == 0 && p.requests != nil {
			page.WriteString(" · [Prune requests](" + tx.Call("PruneClosed", args...) + ")")
		}
		return page.String() + "\n"
	}
	if program.Pruned || p.requests == nil {
		return "# Approval Matrix\n\nRequest records were pruned."
	}
	item := p.request(itemID)
	if item == nil {
		return "# Approval Matrix\n\nRequest not found."
	}
	req := GetRequest(id, lane, itemID)
	prior := budget.Subtract(req.Exposure, req.Reservation.Requested)
	var page strings.Builder
	page.WriteString("# Request " + number(itemID) + "\n\n**Status** " + req.Reservation.Status +
		" · **Tier** " + strconv.Itoa(req.Tier) +
		" · **Amount** " + budget.MarkdownText(program.FormatAmount(req.Reservation.Amount)) +
		" · **Period exposure** " + budget.MarkdownText(program.FormatAmount(req.Exposure)) + "\n\n")
	if prior > 0 {
		page.WriteString("Tier " + strconv.Itoa(req.Tier) + " because this recipient already has " +
			budget.FormatInt(prior) + " filed this period.\n\n")
	} else {
		page.WriteString("Tier " + strconv.Itoa(req.Tier) + " based on period exposure " +
			budget.FormatInt(req.Exposure) + ".\n\n")
	}
	page.WriteString("**Memo** " + budget.MarkdownText(req.Reservation.Memo) +
		"\n\n**Evidence** `" + req.Evidence + "`\n")
	if req.ApprovedAmount > 0 && req.Reason != "" && req.Reservation.Status == treasury.Approved {
		page.WriteString("\n**Partial approval** " + budget.MarkdownText(program.FormatAmount(req.ApprovedAmount)) +
			" · **Reason** " + budget.MarkdownText(req.Reason) + "\n")
	}
	if req.Tier >= 2 {
		fv := req.FinanceVote
		if fv == "" {
			fv = "—"
		}
		page.WriteString("\n**Finance officer vote** " + fv + "\n")
	}
	if req.Tier == 3 {
		page.WriteString("\n| Reviewer seat | Current address | Vote | Signed by |\n| --- | --- | --- | --- |\n")
		for i, reviewer := range p.roles.Reviewers {
			var vote string
			var signer address
			if i < len(req.Votes) {
				vote, signer = req.Votes[i], req.Voters[i]
			}
			if vote == "" {
				vote = "—"
				if reviewer == req.Reservation.Recipient {
					vote = "Recipient · ineligible"
				} else if reviewer == item.submittedBy {
					vote = "Requester · ineligible"
				} else if item.voted(reviewer) {
					vote = "Already voted"
				}
			}
			page.WriteString("| " + strconv.Itoa(i+1) + " | " + string(reviewer) + " | " + vote + " | " + string(signer) + " |\n")
		}
	}
	if req.Reservation.Status == treasury.Reserved && !req.Reservation.ExpiredAtHeight {
		args = append(args, "itemID", number(itemID))
		if req.Tier == 3 && item.deadlocked(p.roles, req.Reservation.Recipient) {
			page.WriteString("\n[Resolve deadlock](" + tx.Call("ResolveDeadlock", args...) + ")\n")
			return page.String()
		}
		if !item.hasVotes() {
			page.WriteString("\n[Cancel request](" + tx.Call("Cancel", args...) + ")\n")
		}
		evArgs := append(args, "evidence", req.Evidence)
		page.WriteString("\n[Approve](" + tx.Call("Review", append(evArgs, "approve", "true")...) +
			") · [Approve partial](" + tx.Call("ReviewPartial", evArgs...) +
			") · [Reject](" + tx.Call("Review", append(evArgs, "approve", "false")...) + ")\n")
	}
	return page.String()
}

func tierForExposure(exposure int64, limits Limits) int {
	if exposure <= limits.PettyLimit {
		return 1
	}
	if exposure <= limits.StandardLimit {
		return 2
	}
	return 3
}

func parseReviewers(reviewersCSV string, quorum int) []address {
	parts := strings.SplitN(reviewersCSV, ",", 8)
	if len(parts) < 2 || len(parts) > 7 || quorum < 2 || quorum > len(parts) {
		panic("escalation requires 2 to 7 reviewers and a quorum of 2 to the reviewer count")
	}
	reviewers := make([]address, len(parts))
	for i, part := range parts {
		reviewers[i] = address(strings.TrimSpace(part))
	}
	return reviewers
}

func requireLimits(pettyLimit, standardLimit int64) {
	if pettyLimit <= 0 || standardLimit <= pettyLimit {
		panic("limits require 0 < petty limit < standard limit")
	}
}

func requireRoles(roles Roles) {
	budget.RequireAddress(roles.Requester)
	budget.RequireAddress(roles.PettyApprover)
	budget.RequireAddress(roles.FinanceOfficer)
	if roles.Requester == roles.PettyApprover {
		panic("requester cannot be the petty approver")
	}
	if roles.Requester == roles.FinanceOfficer {
		panic("requester cannot be the finance officer")
	}
	if roles.PettyApprover == roles.FinanceOfficer {
		panic("petty approver and finance officer must be distinct")
	}
	for i, reviewer := range roles.Reviewers {
		budget.RequireAddress(reviewer)
		if reviewer == roles.Requester {
			panic("requester cannot be a reviewer")
		}
		if reviewer == roles.FinanceOfficer {
			panic("finance officer cannot be a reviewer")
		}
		for _, previous := range roles.Reviewers[:i] {
			if reviewer == previous {
				panic("reviewers must be distinct")
			}
		}
	}
}

func (item *request) hasVotes() bool {
	if item.financeVote != "" {
		return true
	}
	for _, vote := range item.votes {
		if vote != "" {
			return true
		}
	}
	return false
}

func (item *request) voted(caller address) bool {
	if caller != "" && item.financeVoter == caller {
		return true
	}
	for _, voter := range item.voters {
		if voter != "" && voter == caller {
			return true
		}
	}
	return false
}

func (item *request) recordSeatVote(index int, vote string, caller address) {
	for len(item.votes) <= index {
		item.votes = append(item.votes, "")
		item.voters = append(item.voters, "")
	}
	item.votes[index], item.voters[index] = vote, caller
}

func (item *request) tally(reviewers []address, recipient address) (approvals, rejections, remaining int) {
	for _, vote := range item.votes {
		switch vote {
		case treasury.Approved:
			approvals++
		case treasury.Rejected:
			rejections++
		}
	}
	for i, reviewer := range reviewers {
		if i < len(item.votes) && item.votes[i] != "" {
			continue
		}
		if reviewer != recipient && reviewer != item.submittedBy && !item.voted(reviewer) {
			remaining++
		}
	}
	return
}

func (item *request) deadlocked(roles Roles, recipient address) bool {
	approvals, rejections, remaining := item.tally(roles.Reviewers, recipient)
	financeCanApprove := item.financeVote == treasury.Approved ||
		(item.financeVote == "" &&
			roles.FinanceOfficer != recipient &&
			roles.FinanceOfficer != item.submittedBy &&
			!item.voted(roles.FinanceOfficer))
	approvalPossible := financeCanApprove && approvals+remaining >= roles.Quorum
	return !approvalPossible && rejections+remaining < roles.Quorum
}

func (p *laneConfig) filedKey(period int64, recipient address) string {
	return number(period) + "/" + string(recipient)
}

func (p *laneConfig) filedAmount(period int64, recipient address) int64 {
	if p.filed == nil {
		return 0
	}
	v, _ := p.filed.Get(p.filedKey(period, recipient)).(int64)
	return v
}

func (p *laneConfig) addFiled(period int64, recipient address, amount int64) {
	key := p.filedKey(period, recipient)
	p.filed.Set(key, budget.Add(p.filedAmount(period, recipient), amount))
}

func (p *laneConfig) removeFiled(period int64, recipient address, amount int64) {
	if p.filed == nil {
		return
	}
	key := p.filedKey(period, recipient)
	next := budget.Subtract(p.filedAmount(period, recipient), amount)
	if next == 0 {
		p.filed.Remove(key)
		return
	}
	p.filed.Set(key, next)
}

func openReservation(programID int64, lane string, itemID int64) treasury.ReservationView {
	reservation := treasury.GetReservation(programID, lane, itemID)
	if reservation.Status != treasury.Reserved || reservation.ExpiredAtHeight {
		panic("request is no longer open for review")
	}
	return reservation
}

func mustLane(programID int64, lane string) *laneConfig {
	p, _ := lanes.Get(budget.PolicyLaneKey(programID, lane)).(*laneConfig)
	if p == nil {
		panic("escalation lane is not configured")
	}
	return p
}

func (p *laneConfig) request(itemID int64) *request {
	if p.requests == nil {
		return nil
	}
	item, _ := p.requests.Get(number(itemID)).(*request)
	return item
}

func (p *laneConfig) mustRequest(itemID int64) *request {
	item := p.request(itemID)
	if item == nil {
		panic("request not found")
	}
	return item
}

func (p *laneConfig) reviewerIndex(caller address) int {
	for i, reviewer := range p.roles.Reviewers {
		if reviewer == caller {
			return i
		}
	}
	return -1
}

func callerAddress(cur realm) address {
	if !cur.IsCurrent() || cur.PkgPath() != realmPath {
		panic("invalid escalation context")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected attached coins")
	}
	return cur.Previous().Address()
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}
