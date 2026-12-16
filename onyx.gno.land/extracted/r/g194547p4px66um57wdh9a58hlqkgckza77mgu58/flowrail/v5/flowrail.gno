// Package flowrail implements a composable, O(1)-scaling, multi-asset
// programmable token streaming, milestone-gated vesting, DAO batch payroll,
// cross-realm capability-banker streaming, and stream-splitting protocol for Gno.land.
package flowrail

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"math"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve/v2"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nt/grc20reg/v0"
)

var (
	realmAddr    address
	realmPkgPath string
)

func init(cur realm) {
	realmAddr = cur.Address()
	realmPkgPath = cur.PkgPath()
	initRouter()
}

func enterGuard() {
	if reentrancyLock {
		panic("flowrail: reentrant call")
	}
	reentrancyLock = true
}

func exitGuard() {
	reentrancyLock = false
}

func normalizeAsset(assetKey string) (key string, symbol string, decimals int, tok *grc20.Token) {
	trimmed := strings.TrimSpace(assetKey)
	if trimmed == "" || trimmed == NativeDenom {
		return NativeDenom, "GNOT", 6, nil
	}
	t := grc20reg.Get(trimmed)
	if t == nil {
		panic("flowrail: unregistered GRC20 asset: " + trimmed)
	}
	return trimmed, t.GetSymbol(), t.GetDecimals(), t
}

func sanitizeMemo(memo string) string {
	m := strings.TrimSpace(memo)
	if len(m) > MaxMemoLen {
		panic("flowrail: memo exceeds max length")
	}
	return m
}

func validateRecipient(sender, recipient address) {
	if !recipient.IsValid() {
		panic("flowrail: invalid recipient address")
	}
	if recipient == sender {
		panic("flowrail: recipient cannot equal sender")
	}
	if recipient == realmAddr {
		panic("flowrail: recipient cannot be protocol realm")
	}
}

// pullFunds brings exact `amount` into protocol custody for EOA or GRC20 callers.
// For native ugnot, enforces direct EOA OriginSend, rejects unexpected denoms,
// and refunds any overpayment.
// For GRC20, rejects accidental native coin sends and pulls via RealmTeller.TransferFrom.
func pullFunds(sender address, assetKey string, tok *grc20.Token, amount int64, rlm realm) {
	if amount <= 0 {
		panic("flowrail: deposit must be positive")
	}
	originSend := unsafe.OriginSend()
	if assetKey == NativeDenom {
		if !rlm.Previous().IsUserCall() {
			panic("flowrail: native ugnot streams require direct user call (or use Create*FromRealm with canonical banker)")
		}
		for _, c := range originSend {
			if c.Denom != NativeDenom {
				panic("flowrail: unexpected coin denom sent: " + c.Denom)
			}
		}
		sent := originSend.AmountOf(NativeDenom)
		if sent < amount {
			panic(ufmt.Sprintf("flowrail: insufficient ugnot sent: need %d, got %d", amount, sent))
		}
		if excess := sent - amount; excess > 0 {
			b := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
			b.SendCoins(rlm.Address(), sender, chain.Coins{chain.NewCoin(NativeDenom, excess)})
		}
		return
	}
	if len(originSend) > 0 {
		panic("flowrail: do not send native coins when funding a GRC20 stream")
	}
	teller := tok.RealmTeller(0, rlm)
	if err := teller.TransferFrom(0, rlm, sender, rlm.Address(), amount); err != nil {
		panic("flowrail: GRC20 TransferFrom failed: " + err.Error())
	}
}

// pullFundsFromCanonicalBanker enables on-chain DAOs and treasury realms to fund
// native ugnot streams safely via Gno v1.8.0's capability-based canonical Banker.
func pullFundsFromCanonicalBanker(sender address, senderBanker banker.Banker, amount int64, rlm realm) {
	if amount <= 0 {
		panic("flowrail: deposit must be positive")
	}
	if senderBanker == nil || !banker.IsCanonical(senderBanker) {
		panic("flowrail: non-canonical banker rejected")
	}
	ro := banker.NewReadonlyBanker()
	before := ro.GetCoin(rlm.Address(), NativeDenom)
	senderBanker.SendCoins(sender, rlm.Address(), chain.Coins{chain.NewCoin(NativeDenom, amount)})
	after := ro.GetCoin(rlm.Address(), NativeDenom)
	if after-before != amount {
		panic("flowrail: canonical banker balance delta mismatch")
	}
}

func pushFunds(assetKey string, to address, amount int64, rlm realm) {
	if amount <= 0 {
		return
	}
	if assetKey == NativeDenom {
		b := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
		b.SendCoins(rlm.Address(), to, chain.Coins{chain.NewCoin(NativeDenom, amount)})
		return
	}
	tok := grc20reg.MustGet(assetKey)
	teller := tok.RealmTeller(0, rlm)
	if err := teller.Transfer(0, rlm, to, amount); err != nil {
		panic("flowrail: GRC20 Transfer failed: " + err.Error())
	}
}

func createStreamInternal(
	sender, recipient address,
	assetKey, symbol string,
	decimals int,
	spec flowcurve.CurveSpec,
	cancelable bool,
	cancelDeadline int64,
	pausable, transferable bool,
	memo string,
	parentID uint64,
	splitDepth uint8,
	recordNewDeposit bool,
) uint64 {
	if err := flowcurve.ValidateSpec(spec); err != nil {
		panic(err.Error())
	}
	if cancelDeadline < 0 {
		panic("flowrail: cancel deadline cannot be negative")
	}
	if !cancelable && cancelDeadline > 0 {
		panic("flowrail: irrevocable stream cannot set cancel deadline")
	}
	nextStreamID++
	id := nextStreamID
	now := time.Now().Unix()

	s := &Stream{
		ID:             id,
		ParentID:       parentID,
		SplitDepth:     splitDepth,
		Sender:         sender,
		Recipient:      recipient,
		AssetKey:       assetKey,
		Symbol:         symbol,
		Decimals:       decimals,
		Spec:           spec,
		Status:         StatusActive,
		Cancelable:     cancelable,
		CancelDeadline: cancelDeadline,
		Pausable:       pausable,
		Transferable:   transferable,
		CreatedAt:      now,
		Memo:           memo,
	}
	saveNewStream(s)

	audit := getOrCreateAudit(assetKey, symbol, decimals)
	audit.StreamCount++
	if recordNewDeposit {
		if audit.TotalDeposited > math.MaxInt64-spec.Deposit {
			panic("flowrail: accounting overflow")
		}
		audit.TotalDeposited += spec.Deposit
		audit.ActiveLocked += spec.Deposit
	}

	chain.Emit(
		"StreamCreated",
		"id", strconv.FormatUint(id, 10),
		"parent_id", strconv.FormatUint(parentID, 10),
		"sender", sender.String(),
		"recipient", recipient.String(),
		"asset", assetKey,
		"curve", spec.Kind.String(),
		"deposit", strconv.FormatInt(spec.Deposit, 10),
		"start", strconv.FormatInt(spec.Start, 10),
		"end", strconv.FormatInt(spec.End, 10),
	)
	return id
}

// CreateLinear creates a continuous linear payment stream.
// Pass start == 0 to start immediately at the current block timestamp.
func CreateLinear(
	cur realm,
	recipient address,
	assetKey string,
	amount, start, end int64,
	cancelable, pausable, transferable bool,
	memo string,
) uint64 {
	enterGuard()
	defer exitGuard()

	sender := cur.Previous().Address()
	validateRecipient(sender, recipient)
	memo = sanitizeMemo(memo)
	key, sym, dec, tok := normalizeAsset(assetKey)

	if start == 0 {
		start = time.Now().Unix()
	}
	spec := flowcurve.CurveSpec{
		Kind:    flowcurve.CurveLinear,
		Deposit: amount,
		Start:   start,
		End:     end,
	}
	if err := flowcurve.ValidateSpec(spec); err != nil {
		panic(err.Error())
	}

	pullFunds(sender, key, tok, amount, cur)
	return createStreamInternal(sender, recipient, key, sym, dec, spec, cancelable, 0, pausable, transferable, memo, 0, 0, true)
}

// CreateLinearFromRealm allows any on-chain Gno DAO or Treasury Realm to open a
// native ugnot Linear stream using its canonical Banker capability (validated
// via banker.IsCanonical), with optional bounded cancelDeadline.
func CreateLinearFromRealm(
	cur realm,
	senderBanker banker.Banker,
	recipient address,
	amount, start, end int64,
	cancelable bool,
	cancelDeadline int64,
	pausable, transferable bool,
	memo string,
) uint64 {
	enterGuard()
	defer exitGuard()

	if cur.Previous().PkgPath() == "" {
		panic("flowrail: CreateLinearFromRealm requires a code realm caller")
	}
	sender := cur.Previous().Address()
	validateRecipient(sender, recipient)
	memo = sanitizeMemo(memo)

	if start == 0 {
		start = time.Now().Unix()
	}
	spec := flowcurve.CurveSpec{
		Kind:    flowcurve.CurveLinear,
		Deposit: amount,
		Start:   start,
		End:     end,
	}
	if err := flowcurve.ValidateSpec(spec); err != nil {
		panic(err.Error())
	}

	pullFundsFromCanonicalBanker(sender, senderBanker, amount, cur)
	return createStreamInternal(sender, recipient, NativeDenom, "GNOT", 6, spec, cancelable, cancelDeadline, pausable, transferable, memo, 0, 0, true)
}

// CreateCliffFromRealm allows an on-chain Gno DAO or Treasury Realm to open a
// native ugnot Cliff+Linear vesting stream via canonical Banker capability.
func CreateCliffFromRealm(
	cur realm,
	senderBanker banker.Banker,
	recipient address,
	amount, start, cliff, cliffAmount, end int64,
	cancelable bool,
	cancelDeadline int64,
	pausable, transferable bool,
	memo string,
) uint64 {
	enterGuard()
	defer exitGuard()

	if cur.Previous().PkgPath() == "" {
		panic("flowrail: CreateCliffFromRealm requires a code realm caller")
	}
	sender := cur.Previous().Address()
	validateRecipient(sender, recipient)
	memo = sanitizeMemo(memo)

	if start == 0 {
		start = time.Now().Unix()
	}
	spec := flowcurve.CurveSpec{
		Kind:        flowcurve.CurveCliffLinear,
		Deposit:     amount,
		Start:       start,
		Cliff:       cliff,
		CliffAmount: cliffAmount,
		End:         end,
	}
	if err := flowcurve.ValidateSpec(spec); err != nil {
		panic(err.Error())
	}

	pullFundsFromCanonicalBanker(sender, senderBanker, amount, cur)
	return createStreamInternal(sender, recipient, NativeDenom, "GNOT", 6, spec, cancelable, cancelDeadline, pausable, transferable, memo, 0, 0, true)
}

// CreateCliff creates a Cliff+Linear vesting stream.
// Set cliffAmount == 0 for standard proportional catch-up at cliff, or > 0 for a custom lump-sum unlock.
func CreateCliff(
	cur realm,
	recipient address,
	assetKey string,
	amount, start, cliff, cliffAmount, end int64,
	cancelable, pausable, transferable bool,
	memo string,
) uint64 {
	enterGuard()
	defer exitGuard()

	sender := cur.Previous().Address()
	validateRecipient(sender, recipient)
	memo = sanitizeMemo(memo)
	key, sym, dec, tok := normalizeAsset(assetKey)

	if start == 0 {
		start = time.Now().Unix()
	}
	spec := flowcurve.CurveSpec{
		Kind:        flowcurve.CurveCliffLinear,
		Deposit:     amount,
		Start:       start,
		Cliff:       cliff,
		CliffAmount: cliffAmount,
		End:         end,
	}
	if err := flowcurve.ValidateSpec(spec); err != nil {
		panic(err.Error())
	}

	pullFunds(sender, key, tok, amount, cur)
	return createStreamInternal(sender, recipient, key, sym, dec, spec, cancelable, 0, pausable, transferable, memo, 0, 0, true)
}

// CreateExponential creates a convex back-loaded power-curve vesting stream (power in {2, 3, 4}).
func CreateExponential(
	cur realm,
	recipient address,
	assetKey string,
	amount, start, end int64,
	power uint8,
	cancelable, pausable, transferable bool,
	memo string,
) uint64 {
	enterGuard()
	defer exitGuard()

	sender := cur.Previous().Address()
	validateRecipient(sender, recipient)
	memo = sanitizeMemo(memo)
	key, sym, dec, tok := normalizeAsset(assetKey)

	if start == 0 {
		start = time.Now().Unix()
	}
	spec := flowcurve.CurveSpec{
		Kind:    flowcurve.CurveExponential,
		Deposit: amount,
		Start:   start,
		End:     end,
		Power:   power,
	}
	if err := flowcurve.ValidateSpec(spec); err != nil {
		panic(err.Error())
	}

	pullFunds(sender, key, tok, amount, cur)
	return createStreamInternal(sender, recipient, key, sym, dec, spec, cancelable, 0, pausable, transferable, memo, 0, 0, true)
}

// CreateTranche creates a milestone-gated stepped vesting stream.
func CreateTranche(
	cur realm,
	recipient address,
	assetKey string,
	start, end int64,
	unlockAtsCSV, amountsCSV, approvalsCSV string,
	cancelable, transferable bool,
	memo string,
) uint64 {
	enterGuard()
	defer exitGuard()

	sender := cur.Previous().Address()
	validateRecipient(sender, recipient)
	memo = sanitizeMemo(memo)
	key, sym, dec, tok := normalizeAsset(assetKey)

	uParts := splitNonEmpty(unlockAtsCSV)
	aParts := splitNonEmpty(amountsCSV)
	rParts := splitNonEmpty(approvalsCSV)
	if len(uParts) == 0 || len(uParts) != len(aParts) || len(uParts) != len(rParts) {
		panic("flowrail: tranche CSV length mismatch")
	}
	if len(uParts) > flowcurve.MaxTranches {
		panic("flowrail: too many tranches")
	}

	tranches := make([]flowcurve.Tranche, len(uParts))
	var total int64
	for i := range uParts {
		ts, err := strconv.ParseInt(strings.TrimSpace(uParts[i]), 10, 64)
		if err != nil {
			panic("flowrail: invalid tranche timestamp")
		}
		amt, err := strconv.ParseInt(strings.TrimSpace(aParts[i]), 10, 64)
		if err != nil || amt <= 0 {
			panic("flowrail: invalid tranche amount")
		}
		reqStr := strings.ToLower(strings.TrimSpace(rParts[i]))
		req := reqStr == "1" || reqStr == "true" || reqStr == "yes"
		if total > math.MaxInt64-amt {
			panic("flowrail: total deposit overflow")
		}
		total += amt
		tranches[i] = flowcurve.Tranche{
			UnlockAt:        ts,
			Amount:          amt,
			RequireApproval: req,
			Approved:        false,
		}
	}

	if start == 0 {
		start = time.Now().Unix()
	}
	spec := flowcurve.CurveSpec{
		Kind:     flowcurve.CurveTranche,
		Deposit:  total,
		Start:    start,
		End:      end,
		Tranches: tranches,
	}
	if err := flowcurve.ValidateSpec(spec); err != nil {
		panic(err.Error())
	}

	pullFunds(sender, key, tok, total, cur)
	return createStreamInternal(sender, recipient, key, sym, dec, spec, cancelable, 0, false, transferable, memo, 0, 0, true)
}

// BatchCreateLinear creates up to MaxBatch linear streams atomically in a
// single transaction (DAO payroll), returning comma-separated created stream IDs.
func BatchCreateLinear(
	cur realm,
	recipientsCSV, amountsCSV string,
	assetKey string,
	start, end int64,
	cancelable, pausable, transferable bool,
	memo string,
) string {
	enterGuard()
	defer exitGuard()

	sender := cur.Previous().Address()
	memo = sanitizeMemo(memo)
	key, sym, dec, tok := normalizeAsset(assetKey)

	rParts := splitNonEmpty(recipientsCSV)
	aParts := splitNonEmpty(amountsCSV)
	if len(rParts) == 0 || len(rParts) != len(aParts) {
		panic("flowrail: batch recipients/amounts length mismatch")
	}
	if len(rParts) > MaxBatch {
		panic("flowrail: batch exceeds MaxBatch")
	}

	if start == 0 {
		start = time.Now().Unix()
	}
	if end <= start {
		panic("flowrail: end must be strictly after start")
	}

	recipients := make([]address, len(rParts))
	amounts := make([]int64, len(aParts))
	var grandTotal int64
	for i := range rParts {
		rec := address(strings.TrimSpace(rParts[i]))
		validateRecipient(sender, rec)
		amt, err := strconv.ParseInt(strings.TrimSpace(aParts[i]), 10, 64)
		if err != nil || amt <= 0 {
			panic("flowrail: invalid batch amount")
		}
		if grandTotal > math.MaxInt64-amt {
			panic("flowrail: batch total overflow")
		}
		recipients[i] = rec
		amounts[i] = amt
		grandTotal += amt
	}

	pullFunds(sender, key, tok, grandTotal, cur)

	ids := make([]string, len(recipients))
	for i := range recipients {
		spec := flowcurve.CurveSpec{
			Kind:    flowcurve.CurveLinear,
			Deposit: amounts[i],
			Start:   start,
			End:     end,
		}
		id := createStreamInternal(sender, recipients[i], key, sym, dec, spec, cancelable, 0, pausable, transferable, memo, 0, 0, true)
		ids[i] = strconv.FormatUint(id, 10)
	}
	return strings.Join(ids, ",")
}

// SetCancelDeadline lets the sender monotonically tighten (shorten) the cancel
// window on an active/paused cancelable stream. It can never extend an existing deadline.
func SetCancelDeadline(cur realm, id uint64, deadline int64) {
	enterGuard()
	defer exitGuard()

	s := mustGetStream(id)
	if cur.Previous().Address() != s.Sender {
		panic("flowrail: only sender can tighten cancel deadline")
	}
	if !s.Cancelable {
		panic("flowrail: stream is already irrevocable")
	}
	if s.Status != StatusActive && s.Status != StatusPaused {
		panic("flowrail: stream is closed")
	}
	if deadline <= 0 {
		panic("flowrail: deadline must be positive")
	}
	if s.CancelDeadline > 0 && deadline >= s.CancelDeadline {
		panic("flowrail: can only tighten existing cancel deadline")
	}
	s.CancelDeadline = deadline
	chain.Emit("CancelDeadlineSet", "id", strconv.FormatUint(s.ID, 10), "deadline", strconv.FormatInt(deadline, 10))
}

// Withdraw claims `amount` (or full withdrawable balance if amount == 0) to the
// stream's recipient. Works on Active, Paused, and Canceled (pull-claimable) streams.
func Withdraw(cur realm, id uint64, amount int64) int64 {
	return withdrawInternal(id, amount, "", true, cur)
}

// WithdrawMax claims the full currently withdrawable balance to the recipient.
func WithdrawMax(cur realm, id uint64) int64 {
	return withdrawInternal(id, 0, "", true, cur)
}

// WithdrawFor is a permissionless cranker entrypoint: any caller (keeper bot,
// DAO treasury, or sender) may trigger settlement of all currently withdrawable
// funds strictly to the stream's Recipient.
func WithdrawFor(cur realm, id uint64) int64 {
	return withdrawInternal(id, 0, "", false, cur)
}

// WithdrawTo allows the stream recipient to claim vested funds to any valid
// destination address (or to themselves when `to == ""`).
func WithdrawTo(cur realm, id uint64, amount int64, to address) int64 {
	return withdrawInternal(id, amount, to, true, cur)
}

func withdrawInternal(id uint64, amount int64, to address, requireRecipient bool, rlm realm) int64 {
	enterGuard()
	defer exitGuard()

	s := mustGetStream(id)
	caller := rlm.Previous().Address()
	if requireRecipient && caller != s.Recipient {
		panic("flowrail: only recipient can withdraw")
	}
	dest := to
	if dest == "" {
		dest = s.Recipient
	}
	if !requireRecipient && dest != s.Recipient {
		panic("flowrail: permissionless WithdrawFor must pay recipient")
	}
	if !dest.IsValid() {
		panic("flowrail: invalid withdrawal destination")
	}

	now := time.Now().Unix()
	avail := s.WithdrawableAt(now)
	if avail <= 0 {
		panic("flowrail: nothing withdrawable yet")
	}
	if amount < 0 {
		panic("flowrail: negative withdrawal amount")
	}
	if amount == 0 {
		amount = avail
	}
	if amount > avail {
		panic(ufmt.Sprintf("flowrail: requested %d exceeds withdrawable %d", amount, avail))
	}

	// Checks-Effects-Interactions: update state and audit BEFORE transferring funds.
	s.Withdrawn += amount
	if s.RemainingLocked() == 0 && s.Status != StatusCanceled {
		setStreamStatus(s, StatusDepleted)
	}
	audit := getAudit(s.AssetKey)
	audit.TotalWithdrawn += amount
	audit.ActiveLocked -= amount

	pushFunds(s.AssetKey, dest, amount, rlm)

	chain.Emit(
		"Withdrawn",
		"id", strconv.FormatUint(s.ID, 10),
		"caller", caller.String(),
		"recipient", s.Recipient.String(),
		"to", dest.String(),
		"asset", s.AssetKey,
		"amount", strconv.FormatInt(amount, 10),
	)
	return amount
}

// TopUp lets the sender add funds to an active Linear stream and proportionally
// extend its End time while preserving flow rate and accrued balance.
func TopUp(cur realm, id uint64, addAmount int64) {
	enterGuard()
	defer exitGuard()

	s := mustGetStream(id)
	caller := cur.Previous().Address()
	if caller != s.Sender {
		panic("flowrail: only sender can top up")
	}
	if s.Status != StatusActive {
		panic("flowrail: can only top up active stream")
	}
	if s.Spec.Kind != flowcurve.CurveLinear {
		panic("flowrail: top up currently supports linear streams")
	}
	if addAmount <= 0 {
		panic("flowrail: top up amount must be positive")
	}

	now := time.Now().Unix()
	eff := flowcurve.EffectiveTime(s.Spec, now)
	if eff >= s.Spec.End {
		panic("flowrail: stream has already finished vesting")
	}

	dur := s.Spec.End - s.Spec.Start
	extraDur := flowcurve.MulDiv(dur, addAmount, s.Spec.Deposit)
	if extraDur <= 0 {
		panic("flowrail: top up amount too small to extend duration")
	}
	if s.Spec.Deposit > math.MaxInt64-addAmount {
		panic("flowrail: deposit overflow")
	}
	if s.Spec.End > math.MaxInt64-extraDur {
		panic("flowrail: end timestamp overflow")
	}

	_, _, _, tok := normalizeAsset(s.AssetKey)
	pullFunds(caller, s.AssetKey, tok, addAmount, cur)

	s.Spec.Deposit += addAmount
	s.Spec.End += extraDur

	audit := getAudit(s.AssetKey)
	audit.TotalDeposited += addAmount
	audit.ActiveLocked += addAmount

	chain.Emit(
		"StreamToppedUp",
		"id", strconv.FormatUint(s.ID, 10),
		"added", strconv.FormatInt(addAmount, 10),
		"new_deposit", strconv.FormatInt(s.Spec.Deposit, 10),
		"new_end", strconv.FormatInt(s.Spec.End, 10),
	)
}

// Pause freezes vesting accrual on a pausable active stream.
func Pause(cur realm, id uint64) {
	enterGuard()
	defer exitGuard()

	s := mustGetStream(id)
	if cur.Previous().Address() != s.Sender {
		panic("flowrail: only sender can pause")
	}
	if !s.Pausable {
		panic("flowrail: stream is not pausable")
	}
	if s.Status != StatusActive {
		panic("flowrail: stream is not active")
	}
	now := time.Now().Unix()
	if flowcurve.EffectiveTime(s.Spec, now) >= s.Spec.End {
		panic("flowrail: stream already fully vested")
	}
	s.Spec.PausedAt = now
	setStreamStatus(s, StatusPaused)

	chain.Emit("StreamPaused", "id", strconv.FormatUint(s.ID, 10), "paused_at", strconv.FormatInt(now, 10))
}

// Resume unfreezes a paused stream with zero accrual jump by shifting effective end time.
func Resume(cur realm, id uint64) {
	enterGuard()
	defer exitGuard()

	s := mustGetStream(id)
	if cur.Previous().Address() != s.Sender {
		panic("flowrail: only sender can resume")
	}
	if s.Status != StatusPaused || s.Spec.PausedAt == 0 {
		panic("flowrail: stream is not paused")
	}
	now := time.Now().Unix()
	if now > s.Spec.PausedAt {
		s.Spec.TotalPaused += now - s.Spec.PausedAt
	}
	s.Spec.PausedAt = 0
	setStreamStatus(s, StatusActive)

	chain.Emit(
		"StreamResumed",
		"id", strconv.FormatUint(s.ID, 10),
		"total_paused", strconv.FormatInt(s.Spec.TotalPaused, 10),
	)
}

// ApproveMilestone unlocks an approval-gated tranche on a CurveTranche stream.
func ApproveMilestone(cur realm, id uint64, trancheIndex int) {
	enterGuard()
	defer exitGuard()

	s := mustGetStream(id)
	if cur.Previous().Address() != s.Sender {
		panic("flowrail: only sender can approve milestones")
	}
	if s.Status != StatusActive {
		panic("flowrail: stream is not active")
	}
	if s.Spec.Kind != flowcurve.CurveTranche {
		panic("flowrail: not a tranche stream")
	}
	if trancheIndex < 0 || trancheIndex >= len(s.Spec.Tranches) {
		panic("flowrail: tranche index out of range")
	}
	tr := &s.Spec.Tranches[trancheIndex]
	if !tr.RequireApproval {
		panic("flowrail: tranche does not require approval")
	}
	if tr.Approved {
		panic("flowrail: tranche already approved")
	}
	tr.Approved = true

	chain.Emit(
		"MilestoneApproved",
		"id", strconv.FormatUint(s.ID, 10),
		"tranche_index", strconv.Itoa(trancheIndex),
		"amount", strconv.FormatInt(tr.Amount, 10),
	)
}

// Cancel terminates a cancelable stream using Pull-Safe settlement:
//   - Enforces CancelDeadline if set.
//   - Freezes `CanceledVested` at `now` so the recipient's vested-but-unwithdrawn
//     portion remains safely claimable via Withdraw / WithdrawMax / WithdrawFor
//     (preventing recipient-side DoS against Cancel).
//   - Refunds only the unvested balance immediately to the sender.
//
// Returns (recipientClaimable, senderRefund).
func Cancel(cur realm, id uint64) (recipientClaimable int64, senderRefund int64) {
	enterGuard()
	defer exitGuard()

	s := mustGetStream(id)
	caller := cur.Previous().Address()
	if caller != s.Sender {
		panic("flowrail: only sender can cancel")
	}
	if !s.Cancelable {
		panic("flowrail: stream is irrevocable")
	}
	if s.Status != StatusActive && s.Status != StatusPaused {
		panic("flowrail: stream already closed")
	}

	now := time.Now().Unix()
	if s.CancelDeadline > 0 && now > s.CancelDeadline {
		panic("flowrail: cancel window has expired")
	}

	vested := s.VestedAt(now)
	maxVested := s.Spec.Deposit - s.SplitOut
	if vested > maxVested {
		vested = maxVested
	}
	if vested < s.Withdrawn {
		vested = s.Withdrawn
	}

	recipientClaimable = vested - s.Withdrawn
	remaining := s.RemainingLocked()
	if recipientClaimable > remaining {
		recipientClaimable = remaining
	}
	senderRefund = remaining - recipientClaimable

	// Effects before interactions (Pull-Safe: only unvested is pushed back to sender;
	// vested balance stays locked in custody for recipient to pull anytime).
	s.CanceledVested = vested
	s.Refunded += senderRefund
	s.CanceledAt = now
	s.Spec.PausedAt = 0
	setStreamStatus(s, StatusCanceled)

	audit := getAudit(s.AssetKey)
	audit.TotalRefunded += senderRefund
	audit.ActiveLocked -= senderRefund

	pushFunds(s.AssetKey, s.Sender, senderRefund, cur)

	chain.Emit(
		"StreamCanceled",
		"id", strconv.FormatUint(s.ID, 10),
		"recipient_claimable", strconv.FormatInt(recipientClaimable, 10),
		"sender_refund", strconv.FormatInt(senderRefund, 10),
	)
	return recipientClaimable, senderRefund
}

// TransferStream reassigns all future and unclaimed stream rights to newRecipient.
func TransferStream(cur realm, id uint64, newRecipient address) {
	enterGuard()
	defer exitGuard()

	s := mustGetStream(id)
	caller := cur.Previous().Address()
	if caller != s.Recipient {
		panic("flowrail: only recipient can transfer stream")
	}
	if !s.Transferable {
		panic("flowrail: stream is non-transferable")
	}
	if s.Status != StatusActive && s.Status != StatusPaused {
		panic("flowrail: cannot transfer closed stream")
	}
	if !newRecipient.IsValid() || newRecipient == s.Recipient || newRecipient == s.Sender || newRecipient == realmAddr {
		panic("flowrail: invalid new recipient")
	}

	oldRecipient := s.Recipient
	s.Recipient = newRecipient
	reindexRecipient(s, oldRecipient, newRecipient)

	chain.Emit(
		"StreamTransferred",
		"id", strconv.FormatUint(s.ID, 10),
		"from", oldRecipient.String(),
		"to", newRecipient.String(),
	)
}

// SplitStream lets a recipient composably route `bps` basis points (1..9999) of
// their future unvested stream into a brand-new child stream for `newRecipient`,
// while settling any currently vested balance to themselves and preserving exact
// conservation of funds (zero extra deposit, zero dust).
func SplitStream(cur realm, id uint64, newRecipient address, bps int64) (keepID uint64, childID uint64) {
	enterGuard()
	defer exitGuard()

	s := mustGetStream(id)
	caller := cur.Previous().Address()
	if caller != s.Recipient {
		panic("flowrail: only recipient can split stream")
	}
	if !s.Transferable {
		panic("flowrail: stream is non-transferable")
	}
	if s.Status != StatusActive {
		panic("flowrail: only active streams can be split")
	}
	if s.Spec.Kind == flowcurve.CurveTranche {
		panic("flowrail: milestone tranche streams cannot be percentage-split")
	}
	if s.SplitDepth >= MaxSplitDepth {
		panic("flowrail: max split depth reached")
	}
	if bps <= 0 || bps >= BpsScale {
		panic("flowrail: bps must be in (0, 10000)")
	}
	if !newRecipient.IsValid() || newRecipient == s.Recipient || newRecipient == s.Sender || newRecipient == realmAddr {
		panic("flowrail: invalid split recipient")
	}

	now := time.Now().Unix()
	effEnd := flowcurve.EffectiveEnd(s.Spec, now)
	if now >= effEnd {
		panic("flowrail: stream already finished vesting")
	}

	vested := s.VestedAt(now)
	claimable := vested - s.Withdrawn
	if claimable < 0 {
		claimable = 0
	}
	remaining := s.RemainingLocked()
	if claimable > remaining {
		claimable = remaining
	}
	unvested := remaining - claimable
	if unvested < 2 {
		panic("flowrail: insufficient unvested balance to split")
	}

	childAmt := flowcurve.MulDiv(unvested, bps, BpsScale)
	keepAmt := unvested - childAmt
	if childAmt <= 0 || keepAmt <= 0 {
		panic("flowrail: split allocation rounds to zero")
	}

	segStart := now
	if s.Spec.Start > segStart {
		segStart = s.Spec.Start
	}
	if effEnd <= segStart {
		panic("flowrail: remaining duration is zero")
	}

	s.Withdrawn += claimable
	s.SplitOut = unvested
	setStreamStatus(s, StatusSplit)

	audit := getAudit(s.AssetKey)
	audit.TotalWithdrawn += claimable
	audit.ActiveLocked -= claimable

	buildChildSpec := func(amt int64) flowcurve.CurveSpec {
		if s.Spec.Kind == flowcurve.CurveExponential {
			return flowcurve.CurveSpec{
				Kind:    flowcurve.CurveExponential,
				Deposit: amt,
				Start:   segStart,
				End:     effEnd,
				Power:   s.Spec.Power,
			}
		}
		if s.Spec.Kind == flowcurve.CurveCliffLinear {
			adjCliff := s.Spec.Cliff + s.Spec.TotalPaused
			if now < adjCliff && adjCliff <= effEnd {
				adjStart := s.Spec.Start + s.Spec.TotalPaused
				return flowcurve.CurveSpec{
					Kind:        flowcurve.CurveCliffLinear,
					Deposit:     amt,
					Start:       adjStart,
					Cliff:       adjCliff,
					CliffAmount: flowcurve.MulDiv(s.Spec.CliffAmount, amt, s.Spec.Deposit),
					End:         effEnd,
				}
			}
		}
		return flowcurve.CurveSpec{
			Kind:    flowcurve.CurveLinear,
			Deposit: amt,
			Start:   segStart,
			End:     effEnd,
		}
	}

	nextDepth := s.SplitDepth + 1
	keepID = createStreamInternal(
		s.Sender, s.Recipient, s.AssetKey, s.Symbol, s.Decimals,
		buildChildSpec(keepAmt),
		s.Cancelable, s.CancelDeadline, s.Pausable, s.Transferable,
		s.Memo, s.ID, nextDepth, false,
	)
	childID = createStreamInternal(
		s.Sender, newRecipient, s.AssetKey, s.Symbol, s.Decimals,
		buildChildSpec(childAmt),
		s.Cancelable, s.CancelDeadline, s.Pausable, s.Transferable,
		s.Memo, s.ID, nextDepth, false,
	)

	if claimable > 0 {
		pushFunds(s.AssetKey, s.Recipient, claimable, cur)
	}

	chain.Emit(
		"StreamSplit",
		"parent_id", strconv.FormatUint(s.ID, 10),
		"keep_id", strconv.FormatUint(keepID, 10),
		"child_id", strconv.FormatUint(childID, 10),
		"new_recipient", newRecipient.String(),
		"bps", strconv.FormatInt(bps, 10),
		"settled", strconv.FormatInt(claimable, 10),
	)
	return keepID, childID
}

// ---- Read-Only Queries, O(1) Solvency & Institutional Unlock Calendar ----

// GetStream returns a safe copy of stream `id`.
func GetStream(id uint64) *Stream {
	return mustGetStream(id).Clone()
}

// StreamCount returns the total number of streams created.
func StreamCount() uint64 {
	return nextStreamID
}

// WithdrawableNow returns the currently claimable amount for stream `id`.
func WithdrawableNow(id uint64) int64 {
	return mustGetStream(id).WithdrawableAt(time.Now().Unix())
}

// LiveCustodyBalance returns the real on-chain balance held by this realm for assetKey.
func LiveCustodyBalance(assetKey string) int64 {
	key, _, _, tok := normalizeAsset(assetKey)
	if key == NativeDenom {
		return banker.NewReadonlyBanker().GetCoin(realmAddr, NativeDenom)
	}
	return tok.BalanceOf(realmAddr)
}

// VerifyAccounting verifies global ledger conservation AND live on-chain
// solvency in strict O(1) gas (no full-table scan).
func VerifyAccounting(assetKey string) (bool, string) {
	key, _, _, _ := normalizeAsset(assetKey)
	a := getAudit(key)
	if a == nil {
		return true, "no streams for asset"
	}

	expectedLocked := a.TotalDeposited - a.TotalWithdrawn - a.TotalRefunded
	if expectedLocked != a.ActiveLocked {
		return false, ufmt.Sprintf("ledger mismatch: expected locked %d != audit %d", expectedLocked, a.ActiveLocked)
	}

	liveBal := LiveCustodyBalance(key)
	if liveBal < a.ActiveLocked {
		return false, ufmt.Sprintf("insolvency: live balance %d < locked %d", liveBal, a.ActiveLocked)
	}
	return true, ufmt.Sprintf("PASS (locked=%d, live=%d, surplus=%d)", a.ActiveLocked, liveBal, liveBal-a.ActiveLocked)
}

// AuditStreamSum performs a deep per-stream reconciliation for assetKey,
// verifying Sum(stream.RemainingLocked) == AssetAudit.ActiveLocked.
func AuditStreamSum(assetKey string) (bool, string) {
	key, _, _, _ := normalizeAsset(assetKey)
	a := getAudit(key)
	if a == nil {
		return true, "no streams for asset"
	}
	var sumLocked int64
	ids := listStreamIDsByPrefix(assetStreamIndex, key+"|")
	for _, id := range ids {
		sumLocked += mustGetStream(id).RemainingLocked()
	}
	if sumLocked != a.ActiveLocked {
		return false, ufmt.Sprintf("stream sum mismatch: sum %d != audit %d", sumLocked, a.ActiveLocked)
	}
	return VerifyAccounting(key)
}

// GetUnlockCalendar computes an institutional forward token-unlock schedule
// across all streams of assetKey (capped to 200 most recent active streams per query).
func GetUnlockCalendar(assetKey string) UnlockCalendar {
	key, sym, dec, _ := normalizeAsset(assetKey)
	now := time.Now().Unix()
	cal := UnlockCalendar{
		AssetKey: key,
		Symbol:   sym,
		Decimals: dec,
		ChainNow: now,
	}

	const (
		day   = int64(86400)
		h24   = day
		h7d   = 7 * day
		h30d  = 30 * day
		h90d  = 90 * day
	)

	t24 := now + h24
	t7 := now + h7d
	t30 := now + h30d
	t90 := now + h90d

	ids := listStreamIDsByPrefix(assetStreamIndex, key+"|")
	scanned := 0
	for i := len(ids) - 1; i >= 0 && scanned < 200; i-- {
		s := mustGetStream(ids[i])
		rem := s.RemainingLocked()
		if rem <= 0 {
			continue
		}
		scanned++
		cal.ActiveStreams++
		cal.TotalLocked += rem

		w0 := s.WithdrawableAt(now)
		cal.ClaimableNow += w0
		if s.Status == StatusCanceled || s.Status == StatusPaused {
			// Paused/canceled unvested or frozen amounts do not auto-unlock on wall-clock.
			if rem > w0 {
				cal.Beyond90d += rem - w0
			}
			continue
		}

		w24 := s.WithdrawableAt(t24)
		w7 := s.WithdrawableAt(t7)
		w30 := s.WithdrawableAt(t30)
		w90 := s.WithdrawableAt(t90)

		d24 := w24 - w0
		d7 := w7 - w24
		d30 := w30 - w7
		d90 := w90 - w30
		if d24 < 0 {
			d24 = 0
		}
		if d7 < 0 {
			d7 = 0
		}
		if d30 < 0 {
			d30 = 0
		}
		if d90 < 0 {
			d90 = 0
		}

		cal.Next24h += d24
		cal.Next7d += d7
		cal.Next30d += d30
		cal.Next90d += d90
		if rem > w90 {
			cal.Beyond90d += rem - w90
		}
	}
	return cal
}

// GetUnlockCalendarJSON returns the JSON-encoded Proof-of-Lock Unlock Calendar.
func GetUnlockCalendarJSON(assetKey string) string {
	return GetUnlockCalendar(assetKey).ToJSON()
}

// GetStreamJSON returns a deterministic JSON representation of stream `id`.
func GetStreamJSON(id uint64) string {
	return mustGetStream(id).ToJSON(time.Now().Unix())
}

// ListStreamsJSON returns a paginated JSON array of streams (newest first).
func ListStreamsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 100 {
		limit = 25
	}
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteByte('[')
	idx := 0
	emitted := 0
	streams.ReverseIterate("", "", func(_ string, val any) bool {
		if idx < offset {
			idx++
			return false
		}
		if emitted >= limit {
			return true
		}
		if emitted > 0 {
			b.WriteByte(',')
		}
		b.WriteString(val.(*Stream).ToJSON(now))
		emitted++
		idx++
		return false
	})
	b.WriteByte(']')
	return b.String()
}

// ListUserStreamsJSON returns all streams for `addr` filtered by role ("sender", "recipient", or "all").
func ListUserStreamsJSON(addr address, role string) string {
	now := time.Now().Unix()
	seen := make(map[uint64]bool)
	var ids []uint64
	prefix := addr.String() + "/"

	if role == "sender" || role == "all" || role == "" {
		for _, id := range listStreamIDsByPrefix(senderIndex, prefix) {
			if !seen[id] {
				seen[id] = true
				ids = append(ids, id)
			}
		}
	}
	if role == "recipient" || role == "all" || role == "" {
		for _, id := range listStreamIDsByPrefix(recipientIndex, prefix) {
			if !seen[id] {
				seen[id] = true
				ids = append(ids, id)
			}
		}
	}

	var b strings.Builder
	b.WriteByte('[')
	for i := len(ids) - 1; i >= 0; i-- {
		if i < len(ids)-1 {
			b.WriteByte(',')
		}
		b.WriteString(mustGetStream(ids[i]).ToJSON(now))
	}
	b.WriteByte(']')
	return b.String()
}

// GetStatsJSON returns protocol-wide summary statistics & per-asset audit ledger
// in strict O(A) constant gas (zero scan over streams).
func GetStatsJSON() string {
	var ab strings.Builder
	ab.WriteByte('[')
	first := true
	assetAudits.Iterate("", "", func(_ string, val any) bool {
		a := val.(*AssetAudit)
		ok, _ := VerifyAccounting(a.AssetKey)
		liveBal := LiveCustodyBalance(a.AssetKey)
		if !first {
			ab.WriteByte(',')
		}
		first = false
		ab.WriteString(ufmt.Sprintf(
			`{"assetKey":"%s","symbol":"%s","decimals":%d,"totalDeposited":"%d","totalWithdrawn":"%d",`+
				`"totalRefunded":"%d","activeLocked":"%d","liveBalance":"%d","streamCount":%d,"solvent":%t}`,
			escapeJSON(a.AssetKey), escapeJSON(a.Symbol), a.Decimals,
			a.TotalDeposited, a.TotalWithdrawn, a.TotalRefunded,
			a.ActiveLocked, liveBal, a.StreamCount, ok,
		))
		return false
	})
	ab.WriteByte(']')

	return ufmt.Sprintf(
		`{"realmAddr":"%s","realmPkgPath":"%s","chainNow":%d,"totalStreams":%d,`+
			`"active":%d,"paused":%d,"canceled":%d,"depleted":%d,"split":%d,"assets":%s}`,
		realmAddr.String(), escapeJSON(realmPkgPath), time.Now().Unix(),
		nextStreamID,
		statusCounts[StatusActive], statusCounts[StatusPaused],
		statusCounts[StatusCanceled], statusCounts[StatusDepleted], statusCounts[StatusSplit],
		ab.String(),
	)
}

func splitNonEmpty(csv string) []string {
	if strings.TrimSpace(csv) == "" {
		return nil
	}
	raw := strings.Split(csv, ",")
	out := make([]string, 0, len(raw))
	for _, s := range raw {
		t := strings.TrimSpace(s)
		if t != "" {
			out = append(out, t)
		}
	}
	return out
}
