package treasury

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
)

type capChange struct {
	periodCap int64
	itemCap   int64
	eta       int64
}

func ProposeSponsorTransfer(cur realm, programID int64, nextSponsor address) {
	p := sponsorProgram(programID, callerAddress(cur))
	if p.status == Canceled {
		panic("draft was canceled")
	}
	budget.RequireAddress(nextSponsor)
	if nextSponsor == p.sponsor || nextSponsor == cur.Address() {
		panic("choose a different sponsor outside the treasury")
	}
	p.pendingSponsor = nextSponsor
	chain.Emit("SponsorTransferProposed", "program", number(programID),
		"sponsor", string(p.sponsor), "pending_sponsor", string(nextSponsor))
}

func AcceptSponsorTransfer(cur realm, programID int64) {
	caller := callerAddress(cur)
	p := mustProgram(programID)
	if p.pendingSponsor == "" || caller != p.pendingSponsor {
		panic("only the pending sponsor can accept")
	}
	old := p.sponsor
	p.sponsor, p.pendingSponsor = caller, ""
	p.clearPendingGovernance()
	chain.Emit("SponsorTransferred", "program", number(programID), "old_sponsor", string(old), "sponsor", string(caller))
}

func UpdateReserveFloor(cur realm, programID, newFloor int64) {
	p := sponsorProgram(programID, callerAddress(cur))
	if p.govDelay != 0 {
		panic("governance delay requires QueueReserveFloor and ExecuteReserveFloor")
	}
	p.requireActiveGovernance()
	requireFloor(newFloor)
	p.setReserveFloor(newFloor)
}

// QueueReserveFloor returns the first block at which the change may take effect.
// With a zero delay, the change takes effect immediately.
func QueueReserveFloor(cur realm, programID, newFloor int64) int64 {
	p := sponsorProgram(programID, callerAddress(cur))
	height := p.requireActiveGovernance()
	requireFloor(newFloor)
	if p.govDelay == 0 {
		p.setReserveFloor(newFloor)
		return height
	}
	eta := budget.Add(height, p.govDelay)
	p.pendingFloor, p.pendingFloorETA = newFloor, eta
	chain.Emit("ReserveFloorQueued", "program", number(programID), "reserve_floor", number(newFloor), "eta", number(eta))
	return eta
}

func ExecuteReserveFloor(cur realm, programID int64) {
	callerAddress(cur)
	p := mustProgram(programID)
	requireReady(p.pendingFloorETA, p.requireActiveGovernance())
	p.setReserveFloor(p.pendingFloor)
	p.pendingFloor, p.pendingFloorETA = 0, 0
}

func CancelPendingReserveFloor(cur realm, programID int64) {
	p := sponsorProgram(programID, callerAddress(cur))
	if p.pendingFloorETA == 0 {
		panic("no reserve floor change is queued")
	}
	p.pendingFloor, p.pendingFloorETA = 0, 0
	chain.Emit("ReserveFloorCanceled", "program", number(programID))
}

// QueuePolicyCaps changes an active lane's spending limits without altering prior usage.
func QueuePolicyCaps(cur realm, programID int64, lane string, periodCap, itemCap int64) int64 {
	p := sponsorProgram(programID, callerAddress(cur))
	height := p.requireActiveGovernance()
	rule := p.rule(lane)
	if rule.retired {
		panic("lane is retired")
	}
	if rule.earmark.ledger.Reserved > 0 {
		panic("open holds on this team's earmark must finish before a cap change")
	}
	requireCaps(periodCap, itemCap)
	if p.govDelay == 0 {
		p.setPolicyCaps(rule, periodCap, itemCap)
		return height
	}
	eta := budget.Add(height, p.govDelay)
	rule.pendingCaps = capChange{periodCap: periodCap, itemCap: itemCap, eta: eta}
	chain.Emit("PolicyCapsQueued", "program", number(programID), "lane", lane, "period_cap", number(periodCap),
		"item_cap", number(itemCap), "eta", number(eta))
	return eta
}

func ExecutePolicyCaps(cur realm, programID int64, lane string) {
	callerAddress(cur)
	p := mustProgram(programID)
	rule := p.rule(lane)
	if rule.retired {
		panic("lane is retired")
	}
	pending := rule.pendingCaps
	requireReady(pending.eta, p.requireActiveGovernance())
	p.setPolicyCaps(rule, pending.periodCap, pending.itemCap)
	rule.pendingCaps = capChange{}
}

func CancelPendingPolicyCaps(cur realm, programID int64, lane string) {
	p := sponsorProgram(programID, callerAddress(cur))
	rule := p.rule(lane)
	if rule.pendingCaps.eta == 0 {
		panic("no policy cap change is queued")
	}
	rule.pendingCaps = capChange{}
	chain.Emit("PolicyCapsCanceled", "program", number(programID), "lane", lane)
}

func FreezeLane(cur realm, programID int64, lane string) {
	p := sponsorProgram(programID, callerAddress(cur))
	p.requireOpenProgram()
	rule := p.rule(lane)
	rule.frozen = true
	rule.pendingUnfreezeETA = 0
	chain.Emit("LaneFrozen", "program", number(programID), "lane", lane)
}

func QueueUnfreezeLane(cur realm, programID int64, lane string) int64 {
	p := sponsorProgram(programID, callerAddress(cur))
	height := p.requireOpenProgram()
	rule := p.rule(lane)
	if !rule.frozen {
		panic("lane is not frozen")
	}
	if p.govDelay == 0 {
		rule.frozen = false
		rule.pendingUnfreezeETA = 0
		chain.Emit("LaneUnfrozen", "program", number(programID), "lane", lane)
		return height
	}
	eta := budget.Add(height, p.govDelay)
	rule.pendingUnfreezeETA = eta
	chain.Emit("LaneUnfreezeQueued", "program", number(programID), "lane", lane, "eta", number(eta))
	return eta
}

func ExecuteUnfreezeLane(cur realm, programID int64, lane string) {
	callerAddress(cur)
	p := mustProgram(programID)
	height := p.requireOpenProgram()
	rule := p.rule(lane)
	if !rule.frozen {
		panic("lane is not frozen")
	}
	requireReady(rule.pendingUnfreezeETA, height)
	rule.frozen = false
	rule.pendingUnfreezeETA = 0
	chain.Emit("LaneUnfrozen", "program", number(programID), "lane", lane)
}

func RetirePolicy(cur realm, programID int64, lane string) {
	p := sponsorProgram(programID, callerAddress(cur))
	p.requireOpenProgram()
	rule := p.rule(lane)
	if rule.retired {
		panic("lane is already retired")
	}
	rule.retired = true
	rule.pendingCaps = capChange{}
	chain.Emit("PolicyRetired", "program", number(programID), "lane", lane)
}

func QueueAddPolicy(cur realm, programID int64, lane, policyPath string, periodCap, itemCap int64, canBreachFloor bool) int64 {
	p := sponsorProgram(programID, callerAddress(cur))
	height := p.requireActiveGovernance()
	if len(p.policies)+len(p.pendingPolicies) >= maxPolicies {
		panic("a program can have at most 8 policies")
	}
	budget.RequireLaneName(lane)
	requirePolicyPath(policyPath, cur.PkgPath())
	requireCaps(periodCap, itemCap)
	if _, existing := p.findPendingPolicy(lane); p.findRule(lane) != nil || existing != nil {
		panic("policy lane already added")
	}
	if p.govDelay == 0 {
		p.appendPolicy(lane, policyPath, periodCap, itemCap, canBreachFloor)
		return height
	}
	eta := budget.Add(height, p.govDelay)
	addr := chain.PackageAddress(policyPath)
	p.pendingPolicies = append(p.pendingPolicies, &pendingPolicy{
		lane: lane, path: policyPath, addr: addr, periodCap: periodCap, itemCap: itemCap,
		canBreachFloor: canBreachFloor, eta: eta,
	})
	chain.Emit("PolicyQueued", "program", number(programID), "lane", lane, "path", policyPath,
		"address", string(addr), "period_cap", number(periodCap), "item_cap", number(itemCap),
		"can_breach_floor", strconv.FormatBool(canBreachFloor), "eta", number(eta))
	return eta
}

func ExecuteAddPolicy(cur realm, programID int64, lane string) {
	callerAddress(cur)
	p := mustProgram(programID)
	height := p.requireActiveGovernance()
	idx, pp := p.findPendingPolicy(lane)
	if pp == nil {
		panic("no governance change is queued")
	}
	requireReady(pp.eta, height)
	p.removePendingPolicy(idx)
	p.appendPolicy(pp.lane, pp.path, pp.periodCap, pp.itemCap, pp.canBreachFloor)
}

func CancelPendingPolicy(cur realm, programID int64, lane string) {
	p := sponsorProgram(programID, callerAddress(cur))
	idx, pp := p.findPendingPolicy(lane)
	if pp == nil {
		panic("no pending policy for lane")
	}
	p.removePendingPolicy(idx)
	chain.Emit("PolicyAddCanceled", "program", number(programID), "lane", lane)
}

func (p *program) removePendingPolicy(idx int) {
	copy(p.pendingPolicies[idx:], p.pendingPolicies[idx+1:])
	last := len(p.pendingPolicies) - 1
	p.pendingPolicies[last] = nil
	p.pendingPolicies = p.pendingPolicies[:last]
}

func (p *program) requireActiveGovernance() int64 {
	height := runtime.ChainHeight()
	if p.statusAt(height) != Active {
		panic("governance changes require an active program")
	}
	return height
}

func (p *program) requireOpenProgram() int64 {
	height := runtime.ChainHeight()
	status := p.statusAt(height)
	if status != Active && status != IssuanceClosed {
		panic("action requires an active or issuance-closed program")
	}
	return height
}

func requireReady(eta, height int64) {
	if eta == 0 {
		panic("no governance change is queued")
	}
	if height < eta {
		panic("governance change is timelocked until block " + number(eta))
	}
}

func requireCaps(periodCap, itemCap int64) {
	if itemCap <= 0 || itemCap > periodCap {
		panic("policy caps require 0 < item cap <= period cap")
	}
}

func (p *program) setReserveFloor(newFloor int64) {
	oldFloor := p.reserveFloor
	p.reserveFloor = newFloor
	chain.Emit("ReserveFloorUpdated", "program", number(p.id), "old_floor", number(oldFloor), "reserve_floor", number(newFloor))
}

func (p *program) setPolicyCaps(rule *policy, periodCap, itemCap int64) {
	rule.periodCap, rule.itemCap = periodCap, itemCap
	chain.Emit("PolicyCapsUpdated", "program", number(p.id), "lane", rule.lane,
		"period_cap", number(periodCap), "item_cap", number(itemCap))
}

func (p *program) clearPendingGovernance() {
	p.pendingFloor, p.pendingFloorETA = 0, 0
	p.pendingPolicies = nil
	for _, rule := range p.policies {
		rule.pendingCaps = capChange{}
		rule.pendingUnfreezeETA = 0
	}
}
