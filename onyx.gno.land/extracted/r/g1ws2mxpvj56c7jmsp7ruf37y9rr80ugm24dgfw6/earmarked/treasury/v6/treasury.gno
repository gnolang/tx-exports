// Package treasury holds funds and accounts for reservations across independent policies.
package treasury

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
	"gno.land/p/nt/avl/v0"
)

const (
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

type donorStake struct {
	epoch       int64
	contributed int64
}

type bucket struct {
	ledger     budget.Ledger
	stakes     *avl.Tree // donor address -> donorStake; entries from older epochs count as zero
	live       int64     // sum of live contributions in the current epoch
	liveDonors int       // donors with a live current-epoch stake
	epoch      int64     // incremented when a deposit arrives while live > 0 and backing == 0
	redeemed   *avl.Tree // donor address -> total paid back to that donor (int64)
	donors     *avl.Tree // donor address -> struct{}{}; every address that contributed or redeemed
	refunded   int64     // total paid back through Redeem
	lapsed     int64     // earmark only: money that lapsed into the general fund
	refundPool int64     // set at FinalizeClose: free money left for redemption
	refundLive int64     // set at FinalizeClose: live contributions entitled to refundPool
}

func newBucket() *bucket {
	return &bucket{
		stakes:   avl.NewTree(),
		redeemed: avl.NewTree(),
		donors:   avl.NewTree(),
	}
}

func (b *bucket) backing() int64 {
	return budget.Add(b.ledger.Available, b.ledger.Reserved)
}

func (b *bucket) currentStake(donor address) donorStake {
	st, ok := b.stakes.Get(string(donor)).(donorStake)
	if !ok || st.epoch != b.epoch {
		return donorStake{}
	}
	return st
}

func (b *bucket) contribution(donor address) int64 {
	return b.currentStake(donor).contributed
}

func (b *bucket) redeemedBy(donor address) int64 {
	v, _ := b.redeemed.Get(string(donor)).(int64)
	return v
}

func (b *bucket) startNewEpoch() {
	b.epoch = budget.Add(b.epoch, 1)
	b.live = 0
	b.liveDonors = 0
}

func (b *bucket) addStake(donor address, amount int64) {
	key := string(donor)
	prev := b.currentStake(donor)
	if prev.contributed == 0 {
		b.liveDonors++
	}
	b.stakes.Set(key, donorStake{
		epoch:       b.epoch,
		contributed: budget.Add(prev.contributed, amount),
	})
	b.donors.Set(key, struct{}{})
	b.live = budget.Add(b.live, amount)
}

// previewDeposit validates overflow bounds and epoch transitions for a deposit
// without mutating b. Callers invoke this before moving coins or tokens so a
// refused deposit cannot leave untracked custody.
func (b *bucket) previewDeposit(amount int64) (newEpoch bool) {
	budget.RequirePositive(amount)
	_ = budget.Add(b.ledger.Funded, amount)
	_ = budget.Add(b.ledger.Available, amount)
	if b.live > 0 && b.backing() == 0 {
		_ = budget.Add(b.epoch, 1)
		return true
	}
	_ = budget.Add(b.live, amount)
	return false
}

func (b *bucket) recordContribution(donor address, amount int64) {
	if b.previewDeposit(amount) {
		b.startNewEpoch()
	}
	b.addStake(donor, amount)
	b.ledger = b.ledger.Fund(amount)
}

type pendingPolicy struct {
	lane           string
	path           string
	addr           address
	periodCap      int64
	itemCap        int64
	canBreachFloor bool
	eta            int64
}

type policy struct {
	lane               string
	path               string
	addr               address
	periodCap          int64
	itemCap            int64
	canBreachFloor     bool
	registered         bool
	frozen             bool
	pendingUnfreezeETA int64
	retired            bool
	earmark            *bucket
	pendingCaps        capChange
	lastItemID         int64
	usage              *avl.Tree
	items              *avl.Tree
}

type claim struct {
	recipient address
	amount    int64
	paid      bool
}

type reservation struct {
	id          int64
	payment     claim
	status      string
	period      int64
	deadline    int64
	memo        string
	requested   int64
	fromEarmark int64
	fromGeneral int64
	note        string
}

type program struct {
	id                int64
	sponsor           address
	pendingSponsor    address
	title             string
	asset             string
	status            string
	reserveFloor      int64
	govDelay          int64
	pendingFloor      int64
	pendingFloorETA   int64
	periodBlocks      int64
	issueBlocks       int64
	maxHold           int64
	start             int64
	issueEnd          int64
	issueClosedHeight int64
	closedHeight      int64
	closedPeriod      int64
	pruned            bool
	policies          []*policy
	pendingPolicies   []*pendingPolicy
	general           *bucket
	activeCount       int64
	unpaidClaims      int64
}

var (
	realmPath       = unsafe.CurrentRealm().PkgPath()
	programs        = avl.NewTree()
	latestProgramID int64
)

func CreateProgram(cur realm, title, asset string, reserveFloor, periodBlocks, issueBlocks, maxHold, govDelay int64) int64 {
	sponsor := callerAddress(cur)
	budget.RequireMemo(title)
	requireFloor(reserveFloor)
	if asset == "" {
		asset = budget.Denom
	}
	budget.RequireAsset(asset)
	if isTokenAsset(asset) {
		tokenForAsset(asset)
	}
	if periodBlocks <= 0 || issueBlocks <= 0 || maxHold <= 0 {
		panic("program durations must be positive")
	}
	if periodBlocks > maxScheduleBlocks || issueBlocks > maxScheduleBlocks || maxHold > maxScheduleBlocks {
		panic("program durations cannot exceed 2147483647 blocks")
	}
	if govDelay < 0 || govDelay > maxScheduleBlocks {
		panic("governance delay must be 0 to 2147483647 blocks")
	}
	id := budget.Add(latestProgramID, 1)
	programs.Set(numericKey(id), &program{
		id: id, sponsor: sponsor, title: title, asset: asset, status: Draft, reserveFloor: reserveFloor,
		periodBlocks: periodBlocks, issueBlocks: issueBlocks, maxHold: maxHold, govDelay: govDelay,
		general: newBucket(),
	})
	latestProgramID = id
	chain.Emit("ProgramCreated", "program", number(id), "sponsor", string(sponsor),
		"title", title, "reserve_floor", number(reserveFloor), "asset", asset, "gov_delay", number(govDelay))
	return id
}

func AddPolicy(cur realm, programID int64, lane, policyPath string, periodCap, itemCap int64, canBreachFloor bool) {
	p := sponsorProgram(programID, callerAddress(cur))
	if p.status != Draft {
		panic("policies can only be added to a draft")
	}
	if len(p.policies) == maxPolicies {
		panic("a program can have at most 8 policies")
	}
	budget.RequireLaneName(lane)
	requirePolicyPath(policyPath, cur.PkgPath())
	requireCaps(periodCap, itemCap)
	if p.findRule(lane) != nil {
		panic("policy lane already added")
	}
	p.appendPolicy(lane, policyPath, periodCap, itemCap, canBreachFloor)
}

func (p *program) appendPolicy(lane, policyPath string, periodCap, itemCap int64, canBreachFloor bool) {
	addr := chain.PackageAddress(policyPath)
	p.policies = append(p.policies, &policy{
		lane: lane, path: policyPath, addr: addr, periodCap: periodCap, itemCap: itemCap,
		canBreachFloor: canBreachFloor, earmark: newBucket(), usage: avl.NewTree(), items: avl.NewTree(),
	})
	chain.Emit("PolicyAdded", "program", number(p.id), "lane", lane, "path", policyPath,
		"address", string(addr), "period_cap", number(periodCap), "item_cap", number(itemCap),
		"can_breach_floor", strconv.FormatBool(canBreachFloor))
}

func RemovePolicy(cur realm, programID int64, lane string) {
	p := sponsorProgram(programID, callerAddress(cur))
	if p.status != Draft {
		panic("policies can only be removed from a draft")
	}
	for i, rule := range p.policies {
		if rule.lane == lane {
			copy(p.policies[i:], p.policies[i+1:])
			last := len(p.policies) - 1
			p.policies[last] = nil
			p.policies = p.policies[:last]
			chain.Emit("PolicyRemoved", "program", number(programID), "lane", lane)
			return
		}
	}
	panic("unknown policy lane")
}

func CancelDraft(cur realm, programID int64) {
	p := sponsorProgram(programID, callerAddress(cur))
	if p.status != Draft {
		panic("only a draft can be canceled")
	}
	p.policies = nil
	p.pendingPolicies = nil
	p.pendingSponsor = ""
	p.status = Canceled
	chain.Emit("DraftCanceled", "program", number(programID))
}

func RegisterPolicy(cur realm, programID int64, lane string) {
	requireTreasury(cur)
	requireNoSend()
	p := mustProgram(programID)
	rule := p.rule(lane)
	caller := cur.Previous()
	if !rule.matches(caller.PkgPath(), caller.Address()) {
		panic("caller is not the pinned policy for this lane")
	}
	status := p.statusAt(runtime.ChainHeight())
	if (status != Draft && status != Active) || rule.registered || rule.retired {
		panic("policy registration requires an unregistered lane in a draft or active program")
	}
	rule.registered = true
	chain.Emit("PolicyRegistered", "program", number(programID), "lane", lane, "path", rule.path)
}

// Reserve assigns the next item ID in the lane and returns it with the lane's remaining spendable balance.
func Reserve(cur realm, programID int64, lane string, recipient address, amount, deadline int64, memo string) (int64, int64) {
	p := mustProgram(programID)
	rule := p.policyCaller(cur, lane)
	height := runtime.ChainHeight()
	if p.statusAt(height) != Active {
		panic("program is not accepting reservations")
	}
	if rule.retired {
		panic("lane is retired")
	}
	if rule.frozen {
		panic("lane is frozen")
	}
	if rule.pendingCaps.eta > 0 {
		if height < rule.pendingCaps.eta {
			panic("lane is in its exit window")
		}
		panic("lane has a ready limit change; execute or cancel it first")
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
		case "earmarked_elsewhere":
			panic("funds are earmarked for another lane")
		default:
			panic("shared balance exceeded")
		}
	}

	fromEarmark := min64(amount, rule.earmark.ledger.Available)
	fromGeneral := budget.Subtract(amount, fromEarmark)
	if fromEarmark > 0 {
		rule.earmark.ledger = rule.earmark.ledger.Reserve(fromEarmark)
	}
	if fromGeneral > 0 {
		p.general.ledger = p.general.ledger.Reserve(fromGeneral)
	}

	id := budget.Add(rule.lastItemID, 1)
	item := &reservation{
		id: id, payment: claim{recipient: recipient, amount: amount}, status: Reserved,
		period: period, deadline: deadline, memo: memo,
		requested: amount, fromEarmark: fromEarmark, fromGeneral: fromGeneral,
	}
	p.activeCount = budget.Add(p.activeCount, 1)
	rule.usage.Set(numericKey(period), budget.Add(rule.used(period), amount))
	rule.items.Set(numericKey(id), item)
	rule.lastItemID = id
	p.assertConserved()
	emitItem("Reserved", programID, rule.lane, item)
	return id, p.laneSpendable(rule)
}

func Approve(cur realm, programID int64, lane string, itemID int64) {
	p := mustProgram(programID)
	rule := p.policyCaller(cur, lane)
	if rule.frozen {
		panic("lane is frozen")
	}
	item := rule.pendingBeforeDeadline(itemID)
	p.approve(rule, item, item.payment.amount, "")
}

func ApprovePartial(cur realm, programID int64, lane string, itemID, amount int64, note string) {
	p := mustProgram(programID)
	rule := p.policyCaller(cur, lane)
	if rule.frozen {
		panic("lane is frozen")
	}
	item := rule.pendingBeforeDeadline(itemID)
	budget.RequirePositive(amount)
	if amount > item.payment.amount {
		panic("approved amount exceeds reserved amount")
	}
	budget.RequireMemo(note)
	if amount < item.payment.amount && note == "" {
		panic("partial approval requires a note")
	}
	p.approve(rule, item, amount, note)
}

func (p *program) approve(rule *policy, item *reservation, amount int64, note string) {
	approvedEarmark := min64(amount, item.fromEarmark)
	approvedGeneral := budget.Subtract(amount, approvedEarmark)
	releasedEarmark := budget.Subtract(item.fromEarmark, approvedEarmark)
	releasedGeneral := budget.Subtract(item.fromGeneral, approvedGeneral)
	released := budget.Subtract(item.payment.amount, amount)

	if approvedEarmark > 0 {
		rule.earmark.ledger = rule.earmark.ledger.Approve(approvedEarmark)
	}
	if approvedGeneral > 0 {
		p.general.ledger = p.general.ledger.Approve(approvedGeneral)
	}
	p.releaseParts(rule, releasedEarmark, releasedGeneral)
	if released > 0 {
		rule.reduceUsage(item.period, released)
	}

	item.payment.amount = amount
	item.fromEarmark = approvedEarmark
	item.fromGeneral = approvedGeneral
	item.note = note
	item.status = Approved
	p.activeCount = budget.Subtract(p.activeCount, 1)
	p.unpaidClaims = budget.Add(p.unpaidClaims, amount)
	p.assertConserved()

	chain.Emit("Approved", "program", number(p.id), "lane", rule.lane, "item", number(item.id),
		"recipient", string(item.payment.recipient), "amount", number(amount),
		"requested", number(item.requested), "released", number(released),
		"period", number(item.period), "deadline", number(item.deadline),
		"memo", item.memo, "note", note)
}

func Reject(cur realm, programID int64, lane string, itemID int64) {
	p := mustProgram(programID)
	rule := p.policyCaller(cur, lane)
	p.release(rule, rule.pendingBeforeDeadline(itemID), Rejected, "Rejected")
}

func Cancel(cur realm, programID int64, lane string, itemID int64) {
	p := mustProgram(programID)
	rule := p.policyCaller(cur, lane)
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
	sponsor := callerAddress(cur)
	p := sponsorProgram(programID, sponsor)
	height := runtime.ChainHeight()
	if p.statusAt(height) != Active {
		panic("issuance is not active")
	}
	p.issueClosedHeight = height
	p.status = IssuanceClosed
	p.clearPendingGovernance()
	chain.Emit("IssuanceClosed", "program", number(programID), "sponsor", string(sponsor))
}

// FinalizeClose snapshots pro-rata refund pools per bucket and freezes the period displayed for the program.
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
	for _, rule := range p.policies {
		if avail := rule.earmark.ledger.Available; avail > 0 && rule.earmark.live == 0 {
			rule.earmark.ledger = rule.earmark.ledger.Reserve(avail).Lapse(avail)
			p.absorbLapse(avail)
			rule.earmark.lapsed = budget.Add(rule.earmark.lapsed, avail)
			chain.Emit("EarmarkLapsed", "program", number(p.id), "lane", rule.lane, "amount", number(avail))
		}
	}
	if avail := p.general.ledger.Available; avail > 0 && p.general.live == 0 {
		p.general.addStake(p.sponsor, avail)
	}
	totalRefund := int64(0)
	finalizeBucket := func(b *bucket) {
		b.refundPool = b.ledger.Available
		b.refundLive = b.live
		totalRefund = budget.Add(totalRefund, b.refundPool)
		b.ledger = b.ledger.RefundAvailable()
	}
	finalizeBucket(p.general)
	for _, rule := range p.policies {
		finalizeBucket(rule.earmark)
	}
	p.closedPeriod = p.periodAt(height)
	p.issueClosedHeight = p.issuanceCutoff()
	p.closedHeight = height
	p.status = Closed
	p.clearPendingGovernance()
	p.assertConserved()
	chain.Emit("ProgramClosed", "program", number(programID), "actor", string(cur.Previous().Address()),
		"refund", number(totalRefund), "closed_height", number(height), "closed_period", number(p.closedPeriod))
}

// Withdraw pays an approved item claim. Refunds use Redeem instead.
func Withdraw(cur realm, programID int64, lane string, itemID int64) {
	caller := callerAddress(cur)
	p := mustProgram(programID)
	if lane == budget.RefundLane {
		panic("use Redeem for refunds")
	}
	rule := p.rule(lane)
	item := rule.item(itemID)
	if item == nil || item.status != Approved || item.payment.recipient != caller {
		panic("claim is payable only to its recipient")
	}
	if item.payment.paid {
		panic("claim already paid")
	}
	if item.fromEarmark > 0 {
		rule.earmark.ledger = rule.earmark.ledger.Pay(item.fromEarmark)
	}
	if item.fromGeneral > 0 {
		p.general.ledger = p.general.ledger.Pay(item.fromGeneral)
	}
	p.unpaidClaims = budget.Subtract(p.unpaidClaims, item.payment.amount)
	setOutstanding(p.asset, budget.Subtract(assetOutstanding(p.asset), item.payment.amount))
	item.payment.paid = true
	p.assertConserved()
	p.pay(cur, item.payment.recipient, item.payment.amount)
	chain.Emit("Withdrawn", "program", number(programID), "lane", lane, "item", number(itemID),
		"recipient", string(caller), "amount", number(item.payment.amount))
}

// Redeem pays a donor their pro-rata share of a bucket when closed, retired, or in an exit window.
func Redeem(cur realm, programID int64, earmark string) int64 {
	caller := callerAddress(cur)
	p := mustProgram(programID)
	height := runtime.ChainHeight()
	b := p.bucket(earmark)
	reason := p.redeemReason(earmark, height)
	if reason == "" {
		panic("bucket is not redeemable")
	}
	c := b.contribution(caller)
	if c == 0 {
		panic("no contribution to redeem")
	}
	key := string(caller)
	var amount int64
	if reason == "closed" {
		if b.refundPool == 0 {
			panic("no funds left to redeem")
		}
		amount = budget.MulDiv(c, b.refundPool, b.refundLive)
		b.refundPool = budget.Subtract(b.refundPool, amount)
		b.refundLive = budget.Subtract(b.refundLive, c)
		if amount > 0 {
			b.ledger = b.ledger.Pay(amount)
		}
	} else {
		if b.ledger.Reserved > 0 {
			panic("open holds must finish before an early exit")
		}
		amount = budget.MulDiv(c, b.ledger.Available, b.live)
		if amount == 0 {
			panic("nothing to redeem right now")
		}
		b.ledger = b.ledger.Refund(amount)
	}
	b.stakes.Remove(key)
	b.liveDonors--
	b.live = budget.Subtract(b.live, c)
	if amount > 0 {
		b.redeemed.Set(key, budget.Add(b.redeemedBy(caller), amount))
		b.refunded = budget.Add(b.refunded, amount)
		setOutstanding(p.asset, budget.Subtract(assetOutstanding(p.asset), amount))
	}
	p.assertConserved()
	if amount > 0 {
		p.pay(cur, caller, amount)
	}
	chain.Emit("Redeemed", "program", number(programID), "earmark", earmark,
		"donor", key, "amount", number(amount), "reason", reason)
	return amount
}

func PruneClosed(cur realm, programID int64) int64 {
	p := sponsorProgram(programID, callerAddress(cur))
	if !p.canPrune() {
		panic("pruning requires an unpruned closed program with no unpaid claims or pending reservations")
	}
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
	return p.status == Closed && p.unpaidClaims == 0 && p.activeCount == 0 && !p.pruned
}

func (p *program) aggregateLedger() budget.Ledger {
	total := p.general.ledger
	for _, rule := range p.policies {
		total.Funded = budget.Add(total.Funded, rule.earmark.ledger.Funded)
		total.Available = budget.Add(total.Available, rule.earmark.ledger.Available)
		total.Reserved = budget.Add(total.Reserved, rule.earmark.ledger.Reserved)
		total.Claimable = budget.Add(total.Claimable, rule.earmark.ledger.Claimable)
		total.Paid = budget.Add(total.Paid, rule.earmark.ledger.Paid)
	}
	return total
}

func (b *bucket) assertConserved() {
	b.ledger.AssertConserved()
	if b.live < 0 || b.liveDonors < 0 || b.backing() > b.live || b.live > b.ledger.Funded {
		panic("bucket accounting invariant violated")
	}
}

func (p *program) assertConserved() {
	p.general.assertConserved()
	for _, rule := range p.policies {
		rule.earmark.assertConserved()
	}
	p.aggregateLedger().AssertConserved()
}

func (p *program) bucket(earmark string) *bucket {
	if earmark == "" {
		return p.general
	}
	return p.rule(earmark).earmark
}

func (p *program) fundingBucket(earmark string) *bucket {
	if earmark == "" {
		return p.general
	}
	rule := p.rule(earmark)
	if rule.retired {
		panic("lane is retired")
	}
	if rule.pendingCaps.eta > 0 {
		panic("this team has a queued limit change; deposit after it is applied or canceled")
	}
	return rule.earmark
}

func (p *program) redeemReason(earmark string, height int64) string {
	status := p.statusAt(height)
	if status == Closed {
		return "closed"
	}
	if earmark == "" {
		return ""
	}
	rule := p.rule(earmark)
	if rule.retired {
		return "retired"
	}
	if status == Active && rule.pendingCaps.eta > 0 {
		return "exit_window"
	}
	return ""
}

func (p *program) elsewhereEarmarked(lane string) int64 {
	total := int64(0)
	for _, rule := range p.policies {
		if rule.lane != lane {
			total = budget.Add(total, rule.earmark.ledger.Available)
		}
	}
	return total
}

func (p *program) laneSpendable(rule *policy) int64 {
	generalRoom := p.general.ledger.Available
	if !rule.canBreachFloor {
		if generalRoom <= p.reserveFloor {
			generalRoom = 0
		} else {
			generalRoom -= p.reserveFloor
		}
	}
	return budget.Add(rule.earmark.ledger.Available, generalRoom)
}

func requireFloor(floor int64) {
	if floor < 0 {
		panic("reserve floor must be non-negative")
	}
}

func requirePolicyPath(path, self string) {
	const prefix = "gno.land/r/"
	if len(path) > 256 || !strings.HasPrefix(path, prefix) || path == self {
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

// absorbLapse absorbs lapsed earmark money into the general bucket and records
// a 1:1 sponsor contribution (using the same epoch rule as deposits) so lapsed
// funds do not create unowned surplus.
func (p *program) absorbLapse(amount int64) {
	b := p.general
	if b.live > 0 && b.backing() == 0 {
		b.startNewEpoch()
	}
	b.addStake(p.sponsor, amount)
	b.ledger = b.ledger.Absorb(amount)
}

func (p *program) releaseParts(rule *policy, fromEarmark, fromGeneral int64) {
	if fromEarmark > 0 {
		if rule.earmark.live == 0 {
			rule.earmark.ledger = rule.earmark.ledger.Lapse(fromEarmark)
			p.absorbLapse(fromEarmark)
			rule.earmark.lapsed = budget.Add(rule.earmark.lapsed, fromEarmark)
			chain.Emit("EarmarkLapsed", "program", number(p.id), "lane", rule.lane, "amount", number(fromEarmark))
		} else {
			rule.earmark.ledger = rule.earmark.ledger.Release(fromEarmark)
		}
	}
	if fromGeneral > 0 {
		p.general.ledger = p.general.ledger.Release(fromGeneral)
	}
}

func (p *program) release(rule *policy, item *reservation, status, event string) {
	p.releaseParts(rule, item.fromEarmark, item.fromGeneral)
	p.activeCount = budget.Subtract(p.activeCount, 1)
	rule.reduceUsage(item.period, item.payment.amount)
	item.status = status
	p.assertConserved()
	emitItem(event, p.id, rule.lane, item)
}

func (rule *policy) reduceUsage(period, amount int64) {
	used := budget.Subtract(rule.used(period), amount)
	key := numericKey(period)
	if used == 0 {
		rule.usage.Remove(key)
	} else {
		rule.usage.Set(key, used)
	}
}

func (p *program) statusAt(height int64) string {
	if p.status == Active && height >= p.issueEnd {
		return IssuanceClosed
	}
	return p.status
}

func (p *program) periodAt(height int64) int64 {
	switch p.status {
	case Draft, Canceled:
		return 0
	case Closed:
		return p.closedPeriod
	default:
		if cutoff := p.issuanceCutoff(); height > cutoff {
			height = cutoff
		}
		return budget.PeriodAt(height, p.start, p.periodBlocks)
	}
}

func (p *program) issuanceCutoff() int64 {
	if p.status == IssuanceClosed || p.status == Closed {
		return p.issueClosedHeight
	}
	return p.issueEnd
}

func (p *program) evaluate(rule *policy, period, amount int64) budget.SpendCheck {
	return budget.EvaluateSpend(
		rule.earmark.ledger.Available, p.general.ledger.Available, p.elsewhereEarmarked(rule.lane),
		p.reserveFloor, rule.canBreachFloor, rule.itemCap, rule.periodCap, rule.used(period), amount,
	)
}

func (p *program) findRule(lane string) *policy {
	for _, rule := range p.policies {
		if rule.lane == lane {
			return rule
		}
	}
	return nil
}

func (p *program) findPendingPolicy(lane string) (int, *pendingPolicy) {
	for i, pp := range p.pendingPolicies {
		if pp.lane == lane {
			return i, pp
		}
	}
	return -1, nil
}

func (p *program) rule(lane string) *policy {
	rule := p.findRule(lane)
	if rule == nil {
		panic("unknown policy lane")
	}
	return rule
}

func (p *program) policyCaller(cur realm, lane string) *policy {
	requireTreasury(cur)
	requireNoSend()
	rule := p.rule(lane)
	caller := cur.Previous()
	if !rule.matches(caller.PkgPath(), caller.Address()) {
		panic("caller is not the pinned policy for this lane")
	}
	if !rule.registered {
		panic("policy is not registered")
	}
	return rule
}

func (rule *policy) matches(path string, addr address) bool {
	return path == rule.path && addr == rule.addr
}

func (p *program) findClaim(lane string, itemID int64) *claim {
	if lane == budget.RefundLane {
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

func requireTreasury(cur realm) {
	if !cur.IsCurrent() || cur.PkgPath() != realmPath {
		panic("invalid treasury context")
	}
}

func requireNoSend() {
	if len(unsafe.OriginSend()) != 0 {
		panic("unexpected attached coins")
	}
}

func callerAddress(cur realm) address {
	requireTreasury(cur)
	requireNoSend()
	return cur.Previous().Address()
}

func emitItem(event string, programID int64, lane string, item *reservation) {
	chain.Emit(event, "program", number(programID), "lane", lane, "item", number(item.id),
		"recipient", string(item.payment.recipient), "amount", number(item.payment.amount),
		"from_earmark", number(item.fromEarmark), "from_general", number(item.fromGeneral),
		"period", number(item.period), "deadline", number(item.deadline), "memo", item.memo)
}

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

func numericKey(n int64) string {
	const zeros = "0000000000000000000"
	digits := number(n)
	return zeros[len(digits):] + digits
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}
