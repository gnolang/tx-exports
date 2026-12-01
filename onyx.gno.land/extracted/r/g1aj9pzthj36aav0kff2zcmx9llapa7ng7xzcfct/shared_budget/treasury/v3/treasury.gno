// Package treasury holds funds and accounts for reservations across independent policies.
package treasury

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/budget/v2"
	"gno.land/p/nt/avl/v0"
)

const (
	packagePath             = "gno.land/r/g1aj9pzthj36aav0kff2zcmx9llapa7ng7xzcfct/shared_budget/treasury/v3"
	maxScheduleBlocks int64 = 2147483647
	maxPolicies             = 8

	Draft          = "draft"
	Active         = "active"
	IssuanceClosed = "issuance_closed"
	Closed         = "closed"

	Reserved = "reserved"
	Approved = "approved"
	Rejected = "rejected"
	Canceled = "canceled"
	Expired  = "expired"
)

type policy struct {
	lane           string
	path           string
	addr           address
	periodCap      int64
	itemCap        int64
	canBreachFloor bool
	registered     bool
	lastItemID     int64
	usage          *avl.Tree
	items          *avl.Tree
}

type claim struct {
	recipient address
	amount    int64
	paid      bool
}

type reservation struct {
	id       int64
	payment  claim
	status   string
	period   int64
	deadline int64
	memo     string
}

type program struct {
	id           int64
	sponsor      address
	title        string
	status       string
	reserveFloor int64
	periodBlocks int64
	issueBlocks  int64
	maxHold      int64
	start        int64
	issueEnd     int64
	closedHeight int64
	closedPeriod int64
	pruned       bool
	policies     []*policy
	ledger       budget.Ledger
	activeCount  int64
	refund       claim
}

var (
	programs        = avl.NewTree()
	latestProgramID int64
	outstanding     int64
)

func CreateProgram(cur realm, title string, reserveFloor, periodBlocks, issueBlocks, maxHold int64) int64 {
	sponsor := userCaller(cur, false)
	budget.RequireMemo(title)
	requireFloor(reserveFloor)
	if periodBlocks <= 0 || issueBlocks <= 0 || maxHold <= 0 {
		panic("program durations must be positive")
	}
	if periodBlocks > maxScheduleBlocks || issueBlocks > maxScheduleBlocks || maxHold > maxScheduleBlocks {
		panic("program durations cannot exceed 2147483647 blocks")
	}
	runtime.AssertOriginCall()
	id := budget.Add(latestProgramID, 1)
	programs.Set(numericKey(id), &program{
		id: id, sponsor: sponsor, title: title, status: Draft, reserveFloor: reserveFloor,
		periodBlocks: periodBlocks, issueBlocks: issueBlocks, maxHold: maxHold,
	})
	latestProgramID = id
	chain.Emit("ProgramCreated", "program", number(id), "sponsor", string(sponsor),
		"title", title, "reserve_floor", number(reserveFloor))
	return id
}

func AddPolicy(cur realm, programID int64, lane, policyPath string, periodCap, itemCap int64, canBreachFloor bool) {
	p := sponsorProgram(programID, userCaller(cur, false))
	if p.status != Draft {
		panic("policies can only be added to a draft")
	}
	if len(p.policies) == maxPolicies {
		panic("a program can have at most 8 policies")
	}
	budget.RequireLaneName(lane)
	requirePolicyPath(policyPath)
	if itemCap <= 0 || itemCap > periodCap {
		panic("policy caps require 0 < item cap <= period cap")
	}
	for _, rule := range p.policies {
		if lane == rule.lane {
			panic("policy lane already added")
		}
		if policyPath == rule.path {
			panic("policies must use distinct realm paths")
		}
	}
	runtime.AssertOriginCall()
	addr := chain.PackageAddress(policyPath)
	p.policies = append(p.policies, &policy{
		lane: lane, path: policyPath, addr: addr, periodCap: periodCap, itemCap: itemCap,
		canBreachFloor: canBreachFloor, usage: avl.NewTree(), items: avl.NewTree(),
	})
	chain.Emit("PolicyAdded", "program", number(programID), "lane", lane, "path", policyPath,
		"address", string(addr), "period_cap", number(periodCap), "item_cap", number(itemCap),
		"can_breach_floor", strconv.FormatBool(canBreachFloor))
}

func RegisterPolicy(cur realm, programID int64, lane string) {
	requireTreasury(cur)
	p := mustProgram(programID)
	rule := p.rule(lane)
	caller := cur.Previous()
	if !rule.matches(caller.PkgPath(), caller.Address()) {
		panic("caller is not the pinned policy for this lane")
	}
	if p.status != Draft || rule.registered {
		panic("policy registration requires an unconfigured draft")
	}
	rule.registered = true
	chain.Emit("PolicyRegistered", "program", number(programID), "lane", lane, "path", rule.path)
}

func Open(cur realm, programID int64) {
	sponsor := userCaller(cur, true)
	p := sponsorProgram(programID, sponsor)
	if p.status != Draft || len(p.policies) == 0 {
		panic("opening requires a draft with at least one policy")
	}
	for _, rule := range p.policies {
		if !rule.registered {
			panic("all policies must be registered before opening")
		}
	}
	amount := fundingAmount()
	runtime.AssertOriginCall()
	p.start = runtime.ChainHeight()
	p.issueEnd = budget.Add(p.start, p.issueBlocks)
	p.credit(amount)
	p.status = Active
	chain.Emit("ProgramOpened", "program", number(programID), "sponsor", string(sponsor),
		"amount", number(amount), "start", number(p.start), "issue_end", number(p.issueEnd))
}

func Fund(cur realm, programID int64) {
	sponsor := userCaller(cur, true)
	p := sponsorProgram(programID, sponsor)
	if p.statusAt(runtime.ChainHeight()) != Active {
		panic("program is not accepting funds")
	}
	amount := fundingAmount()
	runtime.AssertOriginCall()
	p.credit(amount)
	chain.Emit("ProgramFunded", "program", number(programID), "sponsor", string(sponsor), "amount", number(amount))
}

func UpdateReserveFloor(cur realm, programID, newFloor int64) {
	p := sponsorProgram(programID, userCaller(cur, false))
	if p.statusAt(runtime.ChainHeight()) != Active {
		panic("reserve floor can only be updated while active")
	}
	requireFloor(newFloor)
	runtime.AssertOriginCall()
	oldFloor := p.reserveFloor
	p.reserveFloor = newFloor
	chain.Emit("ReserveFloorUpdated", "program", number(programID), "old_floor", number(oldFloor), "reserve_floor", number(newFloor))
}

// Reserve assigns the next item ID in the caller's lane and returns it with the remaining available balance.
func Reserve(cur realm, programID int64, recipient address, amount, deadline int64, memo string) (int64, int64) {
	requireTreasury(cur)
	p := mustProgram(programID)
	rule := p.policyCaller(cur)
	height := runtime.ChainHeight()
	if p.statusAt(height) != Active {
		panic("program is not accepting reservations")
	}
	budget.RequireAddress(recipient)
	if recipient == cur.Address() {
		panic("the treasury cannot be an item recipient")
	}
	budget.RequirePositive(amount)
	budget.CheckDeadline(height, deadline, p.maxHold)
	budget.RequireMemo(memo)
	period := p.periodAt(height)
	check := p.evaluate(rule, period, amount)
	if !check.Allowed {
		switch check.BindingConstraint {
		case "item_cap":
			panic("item cap exceeded")
		case "period_cap":
			panic("period cap exceeded")
		case "reserve_floor":
			panic("reserve floor exceeded")
		default:
			panic("shared balance exceeded")
		}
	}

	id := budget.Add(rule.lastItemID, 1)
	item := &reservation{
		id: id, payment: claim{recipient: recipient, amount: amount}, status: Reserved,
		period: period, deadline: deadline, memo: memo,
	}
	p.ledger = p.ledger.Reserve(amount)
	p.activeCount = budget.Add(p.activeCount, 1)
	rule.usage.Set(numericKey(period), budget.Add(rule.used(period), amount))
	rule.items.Set(numericKey(id), item)
	rule.lastItemID = id
	emitItem("Reserved", programID, rule.lane, item)
	return id, p.ledger.Available
}

func Approve(cur realm, programID, itemID int64) {
	requireTreasury(cur)
	p := mustProgram(programID)
	rule := p.policyCaller(cur)
	item := rule.pendingBeforeDeadline(itemID)
	p.ledger = p.ledger.Approve(item.payment.amount)
	p.activeCount = budget.Subtract(p.activeCount, 1)
	item.status = Approved
	emitItem("Approved", programID, rule.lane, item)
}

func Reject(cur realm, programID, itemID int64) {
	requireTreasury(cur)
	p := mustProgram(programID)
	rule := p.policyCaller(cur)
	p.release(rule, rule.pendingBeforeDeadline(itemID), Rejected, "Rejected")
}

func Cancel(cur realm, programID, itemID int64) {
	requireTreasury(cur)
	p := mustProgram(programID)
	rule := p.policyCaller(cur)
	p.release(rule, rule.pendingBeforeDeadline(itemID), Canceled, "Canceled")
}

func Expire(cur realm, programID int64, lane string, itemID int64) {
	requireTreasury(cur)
	requireNoSend()
	p := mustProgram(programID)
	rule := p.rule(lane)
	item := rule.pending(itemID)
	if runtime.ChainHeight() < item.deadline {
		panic("reservation has not reached its deadline")
	}
	p.release(rule, item, Expired, "Expired")
}

func CloseIssuance(cur realm, programID int64) {
	sponsor := userCaller(cur, false)
	p := sponsorProgram(programID, sponsor)
	if p.statusAt(runtime.ChainHeight()) != Active {
		panic("issuance is not active")
	}
	runtime.AssertOriginCall()
	p.status = IssuanceClosed
	chain.Emit("IssuanceClosed", "program", number(programID), "sponsor", string(sponsor))
}

// FinalizeClose creates a sponsor refund and freezes the period displayed for the program.
func FinalizeClose(cur realm, programID int64) {
	requireTreasury(cur)
	requireNoSend()
	p := mustProgram(programID)
	height := runtime.ChainHeight()
	if p.statusAt(height) != IssuanceClosed {
		panic("close issuance before finalization")
	}
	if p.activeCount != 0 {
		panic("program still has active reservations")
	}
	amount := p.ledger.Available
	if amount > 0 {
		p.refund = claim{recipient: p.sponsor, amount: amount}
	}
	p.ledger = p.ledger.RefundAvailable()
	p.closedPeriod = p.periodAt(height)
	p.closedHeight = height
	p.status = Closed
	chain.Emit("ProgramClosed", "program", number(programID), "actor", string(cur.Previous().Address()),
		"refund", number(amount), "closed_height", number(height), "closed_period", number(p.closedPeriod))
}

// Withdraw pays an approved claim. Use lane "refund" and item ID 0 for the sponsor refund.
func Withdraw(cur realm, programID int64, lane string, itemID int64) {
	requireTreasury(cur)
	requireNoSend()
	caller := cur.Previous().Address()
	p := mustProgram(programID)
	payment := p.findClaim(lane, itemID)
	if payment == nil || payment.recipient != caller {
		panic("claim is payable only to its recipient")
	}
	if payment.paid {
		panic("claim already paid")
	}
	p.ledger = p.ledger.Pay(payment.amount)
	outstanding = budget.Subtract(outstanding, payment.amount)
	payment.paid = true
	coins := chain.Coins{chain.NewCoin(budget.Denom, payment.amount)}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), payment.recipient, coins)
	chain.Emit("Withdrawn", "program", number(programID), "lane", lane, "item", number(itemID),
		"recipient", string(caller), "amount", number(payment.amount))
}

func PruneClosed(cur realm, programID int64) int64 {
	p := sponsorProgram(programID, userCaller(cur, false))
	if !p.canPrune() {
		panic("pruning requires an unpruned closed program with no unpaid claims or pending reservations")
	}
	runtime.AssertOriginCall()
	count := int64(0)
	for _, rule := range p.policies {
		count = budget.Add(count, int64(rule.items.Size()))
		rule.items = nil
		rule.usage = nil
	}
	p.pruned = true
	chain.Emit("ProgramPruned", "program", number(programID), "items", number(count))
	return count
}

func (p *program) canPrune() bool {
	return p.status == Closed && p.ledger.Claimable == 0 && p.activeCount == 0 && !p.pruned
}

func requireFloor(floor int64) {
	if floor < 0 {
		panic("reserve floor must be non-negative")
	}
}

func requirePolicyPath(path string) {
	const prefix = "gno.land/r/"
	if len(path) > 256 || !strings.HasPrefix(path, prefix) || path == packagePath {
		panic("expected a versioned policy realm path")
	}
	parts := strings.Split(path[len(prefix):], "/")
	last := len(parts) - 1
	if last < 1 || !versionSuffix(parts[last]) || versionSuffix(parts[last-1]) {
		panic("expected a versioned policy realm path")
	}
	for _, part := range parts {
		if !validPathSegment(part) {
			panic("expected a versioned policy realm path")
		}
	}
}

func versionSuffix(part string) bool {
	if part == "v0" {
		return true
	}
	if len(part) < 2 || part[0] != 'v' || part[1] < '1' || part[1] > '9' {
		return false
	}
	for i := 2; i < len(part); i++ {
		if part[i] < '0' || part[i] > '9' {
			return false
		}
	}
	return true
}

// Each Gno package path segment starts with a letter and has interior separators only.
func validPathSegment(part string) bool {
	if part == "" || part[0] < 'a' || part[0] > 'z' {
		return false
	}
	separator := false
	for i := 1; i < len(part); i++ {
		c := part[i]
		switch {
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9':
			separator = false
		case (c == '-' || c == '_') && !separator:
			separator = true
		default:
			return false
		}
	}
	return !separator
}

func (p *program) credit(amount int64) {
	p.ledger = p.ledger.Fund(amount)
	outstanding = budget.Add(outstanding, amount)
}

func (p *program) release(rule *policy, item *reservation, status, event string) {
	amount := item.payment.amount
	p.ledger = p.ledger.Release(amount)
	p.activeCount = budget.Subtract(p.activeCount, 1)
	used := budget.Subtract(rule.used(item.period), amount)
	key := numericKey(item.period)
	if used == 0 {
		rule.usage.Remove(key)
	} else {
		rule.usage.Set(key, used)
	}
	item.status = status
	emitItem(event, p.id, rule.lane, item)
}

func (p *program) statusAt(height int64) string {
	if p.status == Active && height >= p.issueEnd {
		return IssuanceClosed
	}
	return p.status
}

func (p *program) periodAt(height int64) int64 {
	switch p.status {
	case Draft:
		return 0
	case Closed:
		return p.closedPeriod
	default:
		return budget.PeriodAt(height, p.start, p.periodBlocks)
	}
}

func (p *program) evaluate(rule *policy, period, amount int64) budget.SpendCheck {
	return budget.EvaluateSpend(p.ledger.Available, p.reserveFloor, rule.canBreachFloor,
		rule.itemCap, rule.periodCap, rule.used(period), amount)
}

func (p *program) findRule(lane string) *policy {
	for _, rule := range p.policies {
		if rule.lane == lane {
			return rule
		}
	}
	return nil
}

func (p *program) rule(lane string) *policy {
	rule := p.findRule(lane)
	if rule == nil {
		panic("unknown policy lane")
	}
	return rule
}

func (p *program) policyCaller(cur realm) *policy {
	caller := cur.Previous()
	path, addr := caller.PkgPath(), caller.Address()
	for _, rule := range p.policies {
		if rule.matches(path, addr) {
			if !rule.registered {
				panic("policy is not registered")
			}
			return rule
		}
	}
	panic("caller is not a pinned policy realm")
}

func (rule *policy) matches(path string, addr address) bool {
	return path == rule.path && addr == rule.addr
}

func (p *program) findClaim(lane string, itemID int64) *claim {
	if lane == budget.RefundLane {
		if itemID == 0 && p.refund.amount > 0 {
			return &p.refund
		}
		return nil
	}
	item := p.rule(lane).item(itemID)
	if item == nil || item.status != Approved {
		return nil
	}
	return &item.payment
}

func (rule *policy) used(period int64) int64 {
	if rule.usage == nil {
		return 0
	}
	amount, _ := rule.usage.Get(numericKey(period)).(int64)
	return amount
}

func (rule *policy) item(id int64) *reservation {
	if rule.items == nil || id <= 0 {
		return nil
	}
	item, _ := rule.items.Get(numericKey(id)).(*reservation)
	return item
}

func (rule *policy) pending(id int64) *reservation {
	item := rule.item(id)
	if item == nil || item.status != Reserved {
		panic("reservation is not pending")
	}
	return item
}

func (rule *policy) pendingBeforeDeadline(id int64) *reservation {
	item := rule.pending(id)
	if runtime.ChainHeight() >= item.deadline {
		panic("reservation deadline reached")
	}
	return item
}

func findProgram(id int64) *program {
	if id <= 0 {
		return nil
	}
	p, _ := programs.Get(numericKey(id)).(*program)
	return p
}

func mustProgram(id int64) *program {
	p := findProgram(id)
	if p == nil {
		panic("program not found")
	}
	return p
}

func sponsorProgram(id int64, caller address) *program {
	p := mustProgram(id)
	if p.sponsor != caller {
		panic("only the program sponsor can do that")
	}
	return p
}

func fundingAmount() int64 {
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != budget.Denom || coins[0].Amount <= 0 {
		panic("attach a positive amount of ugnot")
	}
	return coins[0].Amount
}

func requireTreasury(cur realm) {
	if !cur.IsCurrent() || cur.PkgPath() != packagePath {
		panic("invalid treasury context")
	}
}

func requireNoSend() {
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected attached coins")
	}
}

func userCaller(cur realm, payable bool) address {
	requireTreasury(cur)
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("direct treasury call required")
	}
	if !payable {
		requireNoSend()
	}
	return caller.Address()
}

func emitItem(event string, programID int64, lane string, item *reservation) {
	chain.Emit(event, "program", number(programID), "lane", lane, "item", number(item.id),
		"recipient", string(item.payment.recipient), "amount", number(item.payment.amount),
		"period", number(item.period), "deadline", number(item.deadline), "memo", item.memo)
}

func numericKey(n int64) string {
	const zeros = "0000000000000000000"
	digits := number(n)
	return zeros[len(digits):] + digits
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}
