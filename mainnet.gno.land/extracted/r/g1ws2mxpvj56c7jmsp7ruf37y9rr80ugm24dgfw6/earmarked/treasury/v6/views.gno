package treasury

import (
	"chain"
	"chain/banker"
	"chain/runtime"

	"gno.land/p/g1ws2mxpvj56c7jmsp7ruf37y9rr80ugm24dgfw6/earmarked/budget/v4"
)

const MaxPageSize = 20

type BucketView struct {
	Earmark     string // "" for the general fund, else the lane name
	Balance     budget.Ledger
	Contributed int64 // live contributions
	Donors      int   // donors with a live contribution
	Refunded    int64
	Lapsed      int64
	Redeemable  bool // a donor could call Redeem on this bucket now
}

type PolicyView struct {
	Lane               string
	Path               string
	Address            address
	PeriodCap          int64
	ItemCap            int64
	CanBreachFloor     bool
	Registered         bool
	Used               int64
	PendingPeriodCap   int64
	PendingItemCap     int64
	PendingCapsETA     int64
	Frozen             bool
	PendingUnfreezeETA int64
	Retired            bool
	Earmark            BucketView
}

type PendingPolicyView struct {
	Lane           string
	Path           string
	PeriodCap      int64
	ItemCap        int64
	CanBreachFloor bool
	ETA            int64
}

type ProgramView struct {
	ID                 int64
	Title              string
	Sponsor            address
	PendingSponsor     address
	Status             string
	Asset              string
	AssetSymbol        string
	AssetDecimals      int
	ReserveFloor       int64
	GovDelay           int64
	PendingFloor       int64
	PendingFloorETA    int64
	CurrentHeight      int64
	StartHeight        int64
	IssueEndHeight     int64
	IssueClosedHeight  int64
	IssueBlocks        int64
	PeriodBlocks       int64
	MaxHoldBlocks      int64
	CurrentPeriod      int64
	ClosedHeight       int64
	ClosedPeriod       int64
	Pruned             bool
	ActiveReservations int64
	Balance            budget.Ledger
	Policies           []PolicyView
	General            BucketView
	PendingPolicies    []PendingPolicyView
	UnpaidClaims       int64
}

type LaneUsageView struct {
	Lane      string
	Used      int64
	PeriodCap int64
}

type ReservationView struct {
	ID              int64
	Lane            string
	Recipient       address
	Amount          int64
	Status          string
	Period          int64
	Deadline        int64
	Memo            string
	ExpiredAtHeight bool
	Paid            bool
	Requested       int64
	FromEarmark     int64
	FromGeneral     int64
	Note            string
}

type ClaimView struct {
	Exists    bool
	Recipient address
	Amount    int64
	Paid      bool
}

type TokenView struct {
	Exists   bool
	ID       string
	Name     string
	Symbol   string
	Decimals int
}

type StakeView struct {
	Earmark     string
	Contributed int64 // live contribution in the current epoch
	ShareBps    int64 // donor contribution * 10000 / bucket live (floor), 0 if none
	Estimate    int64 // what Redeem would pay now (closed: pool formula; retired/exit window with no open holds: pro-rata available; else 0)
	Redeemed    int64
	Redeemable  bool
}

type DonorView struct {
	Donor  address
	Stakes []StakeView // general first, then lanes in lane order; only buckets where the donor contributed or redeemed
}

type DonorEntryView struct {
	Donor       address
	Contributed int64
	Redeemed    int64
}

func GetTokenMetadata(key string) TokenView {
	token := GetRegisteredToken(key)
	if token == nil {
		return TokenView{}
	}
	return TokenView{Exists: true, ID: token.ID(), Name: token.GetName(), Symbol: token.GetSymbol(), Decimals: token.GetDecimals()}
}

func LatestProgramID() int64 {
	return latestProgramID
}

// ListPrograms returns programs in descending ID order.
func ListPrograms(offset, limit int) []ProgramView {
	requirePage(offset, limit)
	height := runtime.ChainHeight()
	page := make([]ProgramView, 0, limit)
	programs.ReverseIterateByOffset(offset, limit, func(_ string, value any) bool {
		page = append(page, value.(*program).view(height))
		return false
	})
	return page
}

func GetProgram(programID int64) ProgramView {
	return mustProgram(programID).view(runtime.ChainHeight())
}

func GetBucket(programID int64, earmark string) BucketView {
	p := mustProgram(programID)
	return p.bucketView(earmark, p.bucket(earmark), runtime.ChainHeight())
}

func GetDonor(programID int64, donor address) DonorView {
	budget.RequireAddress(donor)
	p := mustProgram(programID)
	height := runtime.ChainHeight()
	var stakes []StakeView
	appendStake := func(earmark string, b *bucket) {
		c := b.contribution(donor)
		r := b.redeemedBy(donor)
		if c == 0 && r == 0 {
			return
		}
		var shareBps, estimate int64
		if c > 0 && b.live > 0 {
			shareBps = budget.MulDiv(c, 10000, b.live)
		}
		reason := p.redeemReason(earmark, height)
		var redeemable bool
		if c > 0 && reason != "" {
			if reason == "closed" {
				if b.refundLive > 0 {
					estimate = budget.MulDiv(c, b.refundPool, b.refundLive)
				}
				redeemable = b.refundPool > 0
			} else if b.ledger.Reserved == 0 && b.live > 0 {
				estimate = budget.MulDiv(c, b.ledger.Available, b.live)
				redeemable = estimate > 0
			}
		}
		stakes = append(stakes, StakeView{
			Earmark:     earmark,
			Contributed: c,
			ShareBps:    shareBps,
			Estimate:    estimate,
			Redeemed:    r,
			Redeemable:  redeemable,
		})
	}
	appendStake("", p.general)
	for _, rule := range p.policies {
		appendStake(rule.lane, rule.earmark)
	}
	return DonorView{Donor: donor, Stakes: stakes}
}

// ListDonors returns donors for a bucket in ascending address order.
func ListDonors(programID int64, earmark string, offset, limit int) []DonorEntryView {
	requirePage(offset, limit)
	b := mustProgram(programID).bucket(earmark)
	page := make([]DonorEntryView, 0, limit)
	b.donors.IterateByOffset(offset, limit, func(key string, _ any) bool {
		donor := address(key)
		page = append(page, DonorEntryView{
			Donor:       donor,
			Contributed: b.contribution(donor),
			Redeemed:    b.redeemedBy(donor),
		})
		return false
	})
	return page
}

// PolicyRenderRoute resolves a policy route against the lanes registered to its realm.
// A bare program route may return several lanes for the caller to display.
func PolicyRenderRoute(path, policyPath string) (ProgramView, []string, int64) {
	id, lane, itemID := budget.ParsePolicyLanePath(path)
	p := findProgram(id)
	if p == nil {
		return ProgramView{}, nil, 0
	}
	var lanes []string
	for _, rule := range p.policies {
		if rule.path == policyPath && rule.registered && (lane == "" || lane == rule.lane) {
			lanes = append(lanes, rule.lane)
		}
	}
	return p.view(runtime.ChainHeight()), lanes, itemID
}

func (p *program) bucketRedeemable(earmark string, b *bucket, height int64) bool {
	if b.live == 0 {
		return false
	}
	reason := p.redeemReason(earmark, height)
	if reason == "" {
		return false
	}
	if reason == "closed" {
		return b.refundPool > 0
	}
	return b.ledger.Reserved == 0 && b.ledger.Available > 0
}

func (p *program) bucketView(earmark string, b *bucket, height int64) BucketView {
	return BucketView{
		Earmark:     earmark,
		Balance:     b.ledger,
		Contributed: b.live,
		Donors:      b.liveDonors,
		Refunded:    b.refunded,
		Lapsed:      b.lapsed,
		Redeemable:  p.bucketRedeemable(earmark, b, height),
	}
}

func (p *program) view(height int64) ProgramView {
	period := p.periodAt(height)
	status := p.statusAt(height)
	// Queued floor, cap and policy changes can only run while the program is active.
	// After issuance ends they are dead, even before FinalizeClose clears them.
	governs := status == Active
	rules := make([]PolicyView, 0, len(p.policies))
	for _, rule := range p.policies {
		caps := rule.pendingCaps
		if !governs {
			caps = capChange{}
		}
		rules = append(rules, PolicyView{
			Lane: rule.lane, Path: rule.path, Address: rule.addr, PeriodCap: rule.periodCap, ItemCap: rule.itemCap,
			CanBreachFloor: rule.canBreachFloor, Registered: rule.registered, Used: rule.used(period),
			PendingPeriodCap: caps.periodCap, PendingItemCap: caps.itemCap, PendingCapsETA: caps.eta,
			Frozen: rule.frozen, PendingUnfreezeETA: rule.pendingUnfreezeETA, Retired: rule.retired,
			Earmark: p.bucketView(rule.lane, rule.earmark, height),
		})
	}
	pending := make([]PendingPolicyView, 0, len(p.pendingPolicies))
	if governs {
		for _, pp := range p.pendingPolicies {
			pending = append(pending, PendingPolicyView{
				Lane: pp.lane, Path: pp.path, PeriodCap: pp.periodCap, ItemCap: pp.itemCap,
				CanBreachFloor: pp.canBreachFloor, ETA: pp.eta,
			})
		}
	}
	pendingFloor, pendingFloorETA := p.pendingFloor, p.pendingFloorETA
	if !governs {
		pendingFloor, pendingFloorETA = 0, 0
	}
	symbol, decimals := p.assetDisplay()
	issueClosedHeight := int64(0)
	if status == IssuanceClosed || status == Closed {
		issueClosedHeight = p.issuanceCutoff()
	}
	return ProgramView{
		ID: p.id, Title: p.title, Sponsor: p.sponsor, PendingSponsor: p.pendingSponsor, Status: status,
		Asset: p.asset, AssetSymbol: symbol, AssetDecimals: decimals, ReserveFloor: p.reserveFloor,
		GovDelay: p.govDelay, PendingFloor: pendingFloor, PendingFloorETA: pendingFloorETA, CurrentHeight: height,
		StartHeight: p.start, IssueEndHeight: p.issueEnd, IssueClosedHeight: issueClosedHeight, IssueBlocks: p.issueBlocks,
		PeriodBlocks: p.periodBlocks, MaxHoldBlocks: p.maxHold, CurrentPeriod: period,
		ClosedHeight: p.closedHeight, ClosedPeriod: p.closedPeriod, Pruned: p.pruned,
		ActiveReservations: p.activeCount, Balance: p.aggregateLedger(), Policies: rules,
		General: p.bucketView("", p.general, height), PendingPolicies: pending, UnpaidClaims: p.unpaidClaims,
	}
}

func (p *program) assetDisplay() (string, int) {
	if isTokenAsset(p.asset) {
		token := tokenForAsset(p.asset)
		return token.GetSymbol(), token.GetDecimals()
	}
	if p.asset == budget.Denom {
		return p.asset, 6
	}
	return p.asset, 0
}

func (view ProgramView) FormatAmount(amount int64) string {
	if view.Asset == budget.Denom {
		return budget.FormatUGNOT(amount)
	}
	return budget.FormatAsset(amount, view.AssetSymbol, view.AssetDecimals)
}

// CheckSpend preflights a reservation amount against an active, registered lane.
func CheckSpend(programID int64, lane string, amount int64) budget.SpendCheck {
	p := mustProgram(programID)
	rule := p.rule(lane)
	height := runtime.ChainHeight()
	if p.statusAt(height) != Active || !rule.registered {
		panic("program is not accepting reservations")
	}
	check := p.evaluate(rule, p.periodAt(height), amount)
	if rule.retired {
		check.Allowed = false
		check.MaxAllowed = 0
		check.Shortfall = amount
		check.BindingConstraint = "lane_retired"
		return check
	}
	if rule.frozen {
		check.Allowed = false
		check.MaxAllowed = 0
		check.Shortfall = amount
		check.BindingConstraint = "lane_frozen"
		return check
	}
	if rule.pendingCaps.eta > 0 {
		check.Allowed = false
		check.MaxAllowed = 0
		check.Shortfall = amount
		check.BindingConstraint = "exit_window"
		return check
	}
	return check
}

func GetLanePeriodUsage(programID int64, lane string, period int64) int64 {
	requirePeriod(period)
	return mustProgram(programID).rule(lane).used(period)
}

func GetPeriodUsage(programID, period int64) []LaneUsageView {
	requirePeriod(period)
	p := mustProgram(programID)
	usage := make([]LaneUsageView, 0, len(p.policies))
	for _, rule := range p.policies {
		usage = append(usage, LaneUsageView{Lane: rule.lane, Used: rule.used(period), PeriodCap: rule.periodCap})
	}
	return usage
}

func GetReservation(programID int64, lane string, itemID int64) ReservationView {
	item := mustProgram(programID).rule(lane).item(itemID)
	if item == nil {
		panic("reservation not found")
	}
	return item.view(lane, runtime.ChainHeight())
}

// ListReservations returns a lane's items in ascending ID order.
func ListReservations(programID int64, lane string, offset, limit int) []ReservationView {
	requirePage(offset, limit)
	rule := mustProgram(programID).rule(lane)
	page := make([]ReservationView, 0, limit)
	if rule.items == nil {
		return page
	}
	height := runtime.ChainHeight()
	rule.items.IterateByOffset(offset, limit, func(_ string, value any) bool {
		page = append(page, value.(*reservation).view(lane, height))
		return false
	})
	return page
}

func GetClaim(programID int64, lane string, itemID int64) ClaimView {
	c := mustProgram(programID).findClaim(lane, itemID)
	if c == nil {
		return ClaimView{}
	}
	return ClaimView{Exists: true, Recipient: c.recipient, Amount: c.amount, Paid: c.paid}
}

// GetTreasuryBalance returns total bank cash and the portion owed to programs.
func GetTreasuryBalance() (int64, int64) {
	return GetTreasuryAssetBalance(budget.Denom)
}

// GetTreasuryAssetBalance returns physical custody and outstanding claims and allocations.
func GetTreasuryAssetBalance(asset string) (int64, int64) {
	budget.RequireAsset(asset)
	addr := chain.PackageAddress(realmPath)
	if isTokenAsset(asset) {
		return tokenForAsset(asset).BalanceOf(addr), assetOutstanding(asset)
	}
	return banker.NewReadonlyBanker().GetCoin(addr, asset), assetOutstanding(asset)
}

func (item *reservation) view(lane string, height int64) ReservationView {
	return ReservationView{
		ID: item.id, Lane: lane, Recipient: item.payment.recipient, Amount: item.payment.amount,
		Status: item.status, Period: item.period, Deadline: item.deadline, Memo: item.memo,
		ExpiredAtHeight: item.status == Reserved && height >= item.deadline, Paid: item.payment.paid,
		Requested: item.requested, FromEarmark: item.fromEarmark, FromGeneral: item.fromGeneral, Note: item.note,
	}
}

func requirePage(offset, limit int) {
	if offset < 0 || limit < 1 || limit > MaxPageSize {
		panic("offset must be non-negative and limit must be 1 to 20")
	}
}

func requirePeriod(period int64) {
	if period < 0 {
		panic("period must be non-negative")
	}
}
