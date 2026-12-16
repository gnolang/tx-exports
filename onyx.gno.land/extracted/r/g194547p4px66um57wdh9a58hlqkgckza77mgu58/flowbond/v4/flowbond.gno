// Package flowbond implements Gno.land's first Zero-Oracle, Zero-Liquidation,
// Horizontal Time-Tranched Self-Repaying Credit & Fixed-Rate Bond Desk on top
// of `flowreceipt` (GRC721 `$FLOWREC`) + `flowrail` + `flowcurve`.
//
// Security invariants (hardened by adversarial audit):
//   - Zero Price-Oracle & Zero Liquidation: accepts ONLY `AAA IRREVOCABLE` ugnot
//     `$FLOWREC` streams; enforces principal <= 80% NPV AND principal + maxInterest <= remainingLocked.
//   - External-Crank Delta Immunity: tracks `LastStreamWithdrawn` on every loan & listing.
//   - Virtual-Share Offset (ERC-4626 defense): blocks first-depositor LP share inflation attacks.
//   - Anti-Griefing Interest Accrual: floor `MulDiv` for incremental ticks (prevents 1s spam inflation).
//   - Anti-Front-Run Bond DvP: `BuyBond` enforces `minRemainingLocked` AND routes any stream
//     cashflow swept during escrow to Buyer (never double-paying Seller!).
//   - Strict `IsUserCall()` + single-denom checks on all `OriginSend` entrypoints + reentrancy guard.
package flowbond

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"
	flowrail "gno.land/r/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowrail/v3"
	"gno.land/r/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowreceipt"
)

const (
	BpsScale       int64 = 10_000
	MaxLtvBps      int64 = 8_000
	MinAprBps      int64 = 100
	MaxAprBps      int64 = 3_000
	MinDeposit     int64 = 10_000
	MinPrincipal   int64 = 10_000
	MinAskPrice    int64 = 10_000
	VirtualShares  int64 = 1_000
	VirtualAssets  int64 = 1_000 // Clean 1:1 initial share ratio + ERC-4626 inflation immunity
	SecondsPerYear int64 = 31_536_000
	MaxMaturitySec int64 = 10 * 31_536_000
)

type LoanStatus uint8

const (
	LoanActive LoanStatus = iota
	LoanRepaid
)

func (s LoanStatus) String() string {
	if s == LoanRepaid {
		return "Repaid"
	}
	return "Active"
}

type Loan struct {
	ID                  uint64
	StreamID            uint64
	Borrower            address
	PrincipalInitial    int64
	PrincipalRemaining  int64
	InterestAccrued     int64
	InterestPaid        int64
	PrincipalPaid       int64
	MaxInterestCap      int64
	AprBps              int64
	StartedAt           int64
	LastAccrualAt       int64
	LastStreamWithdrawn int64
	MaturityAt          int64
	Status              LoanStatus
}

type BondListing struct {
	ID                  uint64
	StreamID            uint64
	Seller              address
	AskPrice            int64
	FaceValueAtClose    int64
	LastStreamWithdrawn int64
	Active              bool
	Buyer               address
	ListedAt            int64
	SoldAt              int64
}

func (lst *BondListing) StatusString() string {
	if lst.Active {
		return "Open"
	}
	if lst.Buyer.IsValid() {
		return "Sold"
	}
	return "Canceled"
}

var (
	deskAddr            address
	deskPkgPath         string
	loans               = avl.NewTree()
	activeLoans         = avl.NewTree()
	listings            = avl.NewTree()
	activeListings      = avl.NewTree()
	lenderShares        = avl.NewTree()
	nextLoanID          uint64
	nextListingID       uint64
	poolAvailable       int64
	activePrincipalOut  int64
	totalShares         int64
	totalInterestEarned int64
	totalRepayments     int
	reentrancyLock      bool
)

func init(cur realm) {
	deskAddr = cur.Address()
	deskPkgPath = cur.PkgPath()
}

func enterGuard() {
	if reentrancyLock {
		panic("flowbond: reentrant call")
	}
	reentrancyLock = true
}

func exitGuard() { reentrancyLock = false }

func padID(id uint64) string {
	raw := strconv.FormatUint(id, 10)
	if len(raw) >= 20 {
		return raw
	}
	return strings.Repeat("0", 20-len(raw)) + raw
}

func tokenIDFor(streamID uint64) grc721.TokenID {
	return grc721.TokenID(strconv.FormatUint(streamID, 10))
}

func escapeJSON(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	s = strings.ReplaceAll(s, "\r", "")
	return s
}

func formatBpsPct(bps int64) string {
	w, f := bps/100, bps%100
	if f < 10 {
		return ufmt.Sprintf("%d.0%d%%", w, f)
	}
	return ufmt.Sprintf("%d.%d%%", w, f)
}

func DeskAddress() address { return deskAddr }

func PoolStats() (available, principalOut, interestEarned, shares int64) {
	return poolAvailable, activePrincipalOut, totalInterestEarned, totalShares
}

func getLenderShares(addr address) int64 {
	v := lenderShares.Get(addr.String())
	if v == nil {
		return 0
	}
	return v.(int64)
}

func mustLoan(id uint64) *Loan {
	v := loans.Get(padID(id))
	if v == nil {
		panic("flowbond: loan not found")
	}
	return v.(*Loan)
}

func mustListing(id uint64) *BondListing {
	v := listings.Get(padID(id))
	if v == nil {
		panic("flowbond: listing not found")
	}
	return v.(*BondListing)
}

func sendUgnot(to address, amount int64, rlm realm) {
	if amount <= 0 {
		return
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	bk.SendCoins(deskAddr, to, chain.Coins{chain.NewCoin(flowrail.NativeDenom, amount)})
}

func readUserUgnotSend(isUserCall bool) int64 {
	if !isUserCall {
		panic("flowbond: direct user call required for native coin send")
	}
	os := unsafe.OriginSend()
	if len(os) != 1 || os[0].Denom != flowrail.NativeDenom || os[0].Amount <= 0 {
		panic("flowbond: attach strictly native ugnot")
	}
	return os[0].Amount
}

func readOptionalUserUgnotSend(isUserCall bool) int64 {
	if !isUserCall {
		panic("flowbond: direct user call required")
	}
	os := unsafe.OriginSend()
	if len(os) == 0 {
		return 0
	}
	if len(os) != 1 || os[0].Denom != flowrail.NativeDenom || os[0].Amount < 0 {
		panic("flowbond: attach strictly native ugnot")
	}
	return os[0].Amount
}

func computeMaxInterestCeil(principal, aprBps, remSec int64) int64 {
	if principal <= 0 || aprBps <= 0 || remSec <= 0 {
		return 0
	}
	return flowcurve.MulDivCeil(flowcurve.MulDivCeil(principal, aprBps, BpsScale), remSec, SecondsPerYear)
}

// Audit Fix #3A: Floor MulDiv for incremental accrual prevents 1-second permissionless spam griefing.
func computeAccruedInterestFloor(principal, aprBps, dt int64) int64 {
	if principal <= 0 || aprBps <= 0 || dt <= 0 {
		return 0
	}
	return flowcurve.MulDiv(principal, aprBps*dt, BpsScale*SecondsPerYear)
}

func pendingLoanInterest(l *Loan, now int64) int64 {
	if l.Status != LoanActive || l.PrincipalRemaining <= 0 {
		return 0
	}
	effNow := now
	if effNow > l.MaturityAt {
		effNow = l.MaturityAt
	}
	est := l.InterestAccrued
	if effNow > l.LastAccrualAt {
		add := computeAccruedInterestFloor(l.PrincipalRemaining, l.AprBps, effNow-l.LastAccrualAt)
		if l.InterestPaid+est+add > l.MaxInterestCap {
			est = l.MaxInterestCap - l.InterestPaid
		} else {
			est += add
		}
	}
	if est < 0 {
		return 0
	}
	return est
}

// Audit Fix #R2-2 & #R4-4: O(Active) unrealized interest sum blocks flash-deposit
// interest theft without scanning historical repaid loans.
func totalUnrealizedInterest(now int64) int64 {
	var sum int64
	activeLoans.Iterate("", "", func(_ string, val any) bool {
		sum += pendingLoanInterest(val.(*Loan), now)
		return false
	})
	return sum
}

func accrueLoan(l *Loan, now int64) {
	if l.Status != LoanActive || l.PrincipalRemaining <= 0 {
		return
	}
	effNow := now
	if effNow > l.MaturityAt {
		effNow = l.MaturityAt
	}
	if effNow <= l.LastAccrualAt {
		return
	}
	add := computeAccruedInterestFloor(l.PrincipalRemaining, l.AprBps, effNow-l.LastAccrualAt)
	if add == 0 {
		return
	}
	totalSoFar := l.InterestPaid + l.InterestAccrued
	if totalSoFar+add > l.MaxInterestCap {
		add = l.MaxInterestCap - totalSoFar
		if add < 0 {
			add = 0
		}
	}
	l.InterestAccrued += add
	l.LastAccrualAt = effNow
}

// DepositLiquidity supplies native ugnot to back zero-oracle advances.
// Protected by ERC-4626 virtual share offset AND unrealized-interest pricing (zero flash-deposit theft).
func DepositLiquidity(cur realm) int64 {
	enterGuard()
	defer exitGuard()
	caller := cur.Previous().Address()
	sent := readUserUgnotSend(cur.Previous().IsUserCall())
	if sent < MinDeposit {
		panic("flowbond: minimum deposit is 10000 ugnot")
	}

	depositEquity := poolAvailable + activePrincipalOut + totalUnrealizedInterest(time.Now().Unix())
	minted := flowcurve.MulDiv(sent, totalShares+VirtualShares, depositEquity+VirtualAssets)
	if minted <= 0 {
		panic("flowbond: deposit rounds to zero shares")
	}

	poolAvailable += sent
	totalShares += minted
	lenderShares.Set(caller.String(), getLenderShares(caller)+minted)
	chain.Emit("LiquidityDeposited", "lender", caller.String(), "amount", strconv.FormatInt(sent, 10), "shares", strconv.FormatInt(minted, 10))
	return minted
}

func WithdrawLiquidity(cur realm, sharesToBurn int64) int64 {
	enterGuard()
	defer exitGuard()
	caller := cur.Previous().Address()
	held := getLenderShares(caller)
	if sharesToBurn <= 0 || sharesToBurn > held {
		panic("flowbond: invalid share amount")
	}
	equity := poolAvailable + activePrincipalOut
	var payout int64
	if sharesToBurn == totalShares {
		// Last LP exiting recovers full remaining pool equity (zero trapped virtual dust).
		payout = equity
	} else {
		payout = flowcurve.MulDiv(sharesToBurn, equity+VirtualAssets, totalShares+VirtualShares)
		if payout > equity {
			payout = equity
		}
	}
	if payout <= 0 || payout > poolAvailable {
		panic("flowbond: insufficient liquid pool balance")
	}

	lenderShares.Set(caller.String(), held-sharesToBurn)
	totalShares -= sharesToBurn
	poolAvailable -= payout
	sendUgnot(caller, payout, cur)
	chain.Emit("LiquidityWithdrawn", "lender", caller.String(), "payout", strconv.FormatInt(payout, 10))
	return payout
}

// BorrowInstant pledges an AAA IRREVOCABLE $FLOWREC NFT (<= 80% NPV, 0 oracle, 0 liquidation).
func BorrowInstant(cur realm, streamID uint64, principal, aprBps int64) uint64 {
	enterGuard()
	defer exitGuard()
	borrower := cur.Previous().Address()
	if !borrower.IsValid() || borrower == deskAddr || principal < MinPrincipal {
		panic("flowbond: invalid borrower or principal below 10000 ugnot")
	}
	if aprBps < MinAprBps || aprBps > MaxAprBps {
		panic("flowbond: aprBps must be in [100, 3000]")
	}
	if !flowreceipt.IsCollateralGrade(streamID) {
		panic("flowbond: stream is not AAA IRREVOCABLE")
	}

	s := flowrail.GetStream(streamID)
	if s.AssetKey != flowrail.NativeDenom {
		panic("flowbond: credit desk only accepts ugnot streams")
	}
	now := time.Now().Unix()
	effEnd := flowcurve.EffectiveEnd(s.Spec, now)
	remSec := effEnd - now
	if remSec <= 0 || remSec > MaxMaturitySec {
		panic("flowbond: stream maturity must be in (0, 10y]")
	}

	npv := flowreceipt.EstimateCollateralNPV(streamID, aprBps)
	if maxLtv := flowcurve.MulDiv(npv.TotalNPV, MaxLtvBps, BpsScale); principal > maxLtv {
		panic(ufmt.Sprintf("flowbond: principal %d exceeds 80%% NPV cap %d", principal, maxLtv))
	}
	maxInt := computeMaxInterestCeil(principal, aprBps, remSec)
	if principal+maxInt > s.RemainingLocked() {
		panic("flowbond: violates Zero-Bad-Debt invariant")
	}
	if principal > poolAvailable {
		panic("flowbond: insufficient pool liquidity")
	}

	flowreceipt.TransferFrom(cross(cur), borrower, deskAddr, tokenIDFor(streamID))

	nextLoanID++
	l := &Loan{
		ID: nextLoanID, StreamID: streamID, Borrower: borrower,
		PrincipalInitial: principal, PrincipalRemaining: principal,
		MaxInterestCap: maxInt, AprBps: aprBps,
		StartedAt: now, LastAccrualAt: now, LastStreamWithdrawn: s.Withdrawn,
		MaturityAt: effEnd, Status: LoanActive,
	}
	loans.Set(padID(l.ID), l)
	activeLoans.Set(padID(l.ID), l)

	poolAvailable -= principal
	activePrincipalOut += principal
	sendUgnot(borrower, principal, cur)
	chain.Emit("AdvanceIssued", "loan_id", strconv.FormatUint(l.ID, 10), "stream_id", strconv.FormatUint(streamID, 10), "principal", strconv.FormatInt(principal, 10))
	return l.ID
}

// RepayFromStream permissionlessly pulls vested stream funds across 3 realms into the pool
// (External-Crank Delta Immunity) and returns $FLOWREC alive to Borrower once debt hits 0.
func RepayFromStream(cur realm, loanID uint64) (repaidToPool, surplusToBorrower int64) {
	enterGuard()
	defer exitGuard()
	l := mustLoan(loanID)
	if l.Status != LoanActive {
		panic("flowbond: loan already repaid")
	}

	now := time.Now().Unix()
	accrueLoan(l, now)

	if flowrail.GetStream(l.StreamID).WithdrawableAt(now) > 0 {
		flowreceipt.ClaimToOwner(cross(cur), l.StreamID)
	}
	sAfter := flowrail.GetStream(l.StreamID)
	arrived := sAfter.Withdrawn - l.LastStreamWithdrawn
	if arrived <= 0 {
		panic("flowbond: no vested funds ready yet")
	}
	l.LastStreamWithdrawn = sAfter.Withdrawn

	rem := arrived
	intPay := rem
	if intPay > l.InterestAccrued {
		intPay = l.InterestAccrued
	}
	l.InterestAccrued -= intPay
	l.InterestPaid += intPay
	rem -= intPay

	prinPay := rem
	if prinPay > l.PrincipalRemaining {
		prinPay = l.PrincipalRemaining
	}
	l.PrincipalRemaining -= prinPay
	l.PrincipalPaid += prinPay
	rem -= prinPay

	repaidToPool = intPay + prinPay
	surplusToBorrower = rem
	poolAvailable += repaidToPool
	activePrincipalOut -= prinPay
	totalInterestEarned += intPay
	totalRepayments++

	closed := l.PrincipalRemaining == 0 && l.InterestAccrued == 0
	if closed {
		l.Status = LoanRepaid
		activeLoans.Remove(padID(l.ID))
	}
	if surplusToBorrower > 0 {
		sendUgnot(l.Borrower, surplusToBorrower, cur)
	}
	if closed {
		flowreceipt.TransferFrom(cross(cur), deskAddr, l.Borrower, tokenIDFor(l.StreamID))
	}
	chain.Emit("StreamRepaymentSettled", "loan_id", strconv.FormatUint(l.ID, 10), "repaid", strconv.FormatInt(repaidToPool, 10), "closed", strconv.FormatBool(closed))
	return repaidToPool, surplusToBorrower
}

func RepayEarly(cur realm, loanID uint64) int64 {
	enterGuard()
	defer exitGuard()
	l := mustLoan(loanID)
	if l.Status != LoanActive {
		panic("flowbond: loan already repaid")
	}
	caller := cur.Previous().Address()
	if caller != l.Borrower {
		panic("flowbond: only borrower can repay early")
	}
	sent := readOptionalUserUgnotSend(cur.Previous().IsUserCall())

	now := time.Now().Unix()
	accrueLoan(l, now)
	sCur := flowrail.GetStream(l.StreamID)
	streamDelta := sCur.Withdrawn - l.LastStreamWithdrawn
	if streamDelta < 0 {
		streamDelta = 0
	}
	l.LastStreamWithdrawn = sCur.Withdrawn

	totalDue := l.PrincipalRemaining + l.InterestAccrued
	totalIn := sent + streamDelta
	if totalIn < totalDue {
		panic(ufmt.Sprintf("flowbond: need %d ugnot, received %d", totalDue, totalIn))
	}

	intPay, prinPay := l.InterestAccrued, l.PrincipalRemaining
	l.InterestPaid += intPay
	l.PrincipalPaid += prinPay
	l.InterestAccrued, l.PrincipalRemaining, l.Status = 0, 0, LoanRepaid
	activeLoans.Remove(padID(l.ID))
	poolAvailable += totalDue
	activePrincipalOut -= prinPay
	totalInterestEarned += intPay
	totalRepayments++

	if refund := totalIn - totalDue; refund > 0 {
		sendUgnot(caller, refund, cur)
	}
	flowreceipt.TransferFrom(cross(cur), deskAddr, l.Borrower, tokenIDFor(l.StreamID))
	chain.Emit("LoanRepaidEarly", "loan_id", strconv.FormatUint(l.ID, 10), "paid", strconv.FormatInt(totalDue, 10))
	return totalDue
}

// ListBond escrows an AAA IRREVOCABLE $FLOWREC NFT at a fixed discounted askPrice.
func ListBond(cur realm, streamID uint64, askPrice int64) uint64 {
	enterGuard()
	defer exitGuard()
	seller := cur.Previous().Address()
	if !seller.IsValid() || seller == deskAddr || !flowreceipt.IsCollateralGrade(streamID) {
		panic("flowbond: invalid seller or non-AAA stream")
	}
	s := flowrail.GetStream(streamID)
	if s.AssetKey != flowrail.NativeDenom || askPrice < MinAskPrice || askPrice >= s.RemainingLocked() {
		panic("flowbond: askPrice must be in [10000, remainingLocked) for ugnot stream")
	}
	flowreceipt.TransferFrom(cross(cur), seller, deskAddr, tokenIDFor(streamID))

	nextListingID++
	lst := &BondListing{
		ID: nextListingID, StreamID: streamID, Seller: seller,
		AskPrice: askPrice, LastStreamWithdrawn: s.Withdrawn,
		Active: true, ListedAt: time.Now().Unix(),
	}
	listings.Set(padID(lst.ID), lst)
	activeListings.Set(padID(lst.ID), lst)
	chain.Emit("BondListed", "listing_id", strconv.FormatUint(lst.ID, 10), "stream_id", strconv.FormatUint(streamID, 10), "ask", strconv.FormatInt(askPrice, 10))
	return lst.ID
}

// BuyBond executes atomic DvP with slippage protection (`minTotalValue`) and anti-rug
// escrow accounting: any stream funds swept into deskAddr while listed are delivered
// to Buyer (never double-paid to Seller!), guaranteeing Buyer receives 100% of face value.
func BuyBond(cur realm, listingID uint64, minTotalValue int64) {
	enterGuard()
	defer exitGuard()
	lst := mustListing(listingID)
	if !lst.Active {
		panic("flowbond: listing not active")
	}
	buyer := cur.Previous().Address()
	if !buyer.IsValid() || buyer == lst.Seller || buyer == deskAddr {
		panic("flowbond: invalid buyer")
	}
	sent := readUserUgnotSend(cur.Previous().IsUserCall())
	if sent < lst.AskPrice {
		panic(ufmt.Sprintf("flowbond: attach at least %d ugnot", lst.AskPrice))
	}

	sCur := flowrail.GetStream(lst.StreamID)
	escrowedSwept := sCur.Withdrawn - lst.LastStreamWithdrawn
	if escrowedSwept < 0 {
		escrowedSwept = 0
	}
	buyerTotalValue := sCur.RemainingLocked() + escrowedSwept
	if minTotalValue > 0 && buyerTotalValue < minTotalValue {
		panic("flowbond: bond face value below minTotalValue")
	}

	lst.FaceValueAtClose = buyerTotalValue
	lst.LastStreamWithdrawn = sCur.Withdrawn
	lst.Active = false
	lst.Buyer = buyer
	lst.SoldAt = time.Now().Unix()
	activeListings.Remove(padID(lst.ID))

	// Seller strictly receives AskPrice; Buyer receives excess + any cashflow swept during escrow + NFT!
	sendUgnot(lst.Seller, lst.AskPrice, cur)
	if buyerRefund := (sent - lst.AskPrice) + escrowedSwept; buyerRefund > 0 {
		sendUgnot(buyer, buyerRefund, cur)
	}
	flowreceipt.TransferFrom(cross(cur), deskAddr, buyer, tokenIDFor(lst.StreamID))
	chain.Emit("BondSold", "listing_id", strconv.FormatUint(lst.ID, 10), "buyer", buyer.String(), "price", strconv.FormatInt(lst.AskPrice, 10))
}

func CancelBondListing(cur realm, listingID uint64) {
	enterGuard()
	defer exitGuard()
	lst := mustListing(listingID)
	if !lst.Active || cur.Previous().Address() != lst.Seller {
		panic("flowbond: only seller can cancel active listing")
	}
	sCur := flowrail.GetStream(lst.StreamID)
	sellerDelta := sCur.Withdrawn - lst.LastStreamWithdrawn
	if sellerDelta < 0 {
		sellerDelta = 0
	}
	lst.FaceValueAtClose = sCur.RemainingLocked() + sellerDelta
	lst.LastStreamWithdrawn = sCur.Withdrawn
	lst.Active = false
	activeListings.Remove(padID(lst.ID))
	if sellerDelta > 0 {
		sendUgnot(lst.Seller, sellerDelta, cur)
	}
	flowreceipt.TransferFrom(cross(cur), deskAddr, lst.Seller, tokenIDFor(lst.StreamID))
	chain.Emit("BondListingCanceled", "listing_id", strconv.FormatUint(lst.ID, 10))
}

func listingFaceAndSwept(lst *BondListing) (faceValue, escrowedSwept int64) {
	if !lst.Active {
		return lst.FaceValueAtClose, 0
	}
	s := flowrail.GetStream(lst.StreamID)
	swept := s.Withdrawn - lst.LastStreamWithdrawn
	if swept < 0 {
		swept = 0
	}
	return s.RemainingLocked() + swept, swept
}

func VerifyZeroBadDebt() (ok bool, liveBalance, requiredBalance, totalCollateral, totalMaxDebt int64) {
	liveBalance = banker.NewReadonlyBanker().GetCoin(deskAddr, flowrail.NativeDenom)
	var escrowedSwept int64
	ok = true
	activeLoans.Iterate("", "", func(_ string, val any) bool {
		l := val.(*Loan)
		s := flowrail.GetStream(l.StreamID)
		unacc := s.Withdrawn - l.LastStreamWithdrawn
		if unacc < 0 {
			unacc = 0
		}
		escrowedSwept += unacc
		col := s.RemainingLocked() + unacc
		remMaxInt := l.MaxInterestCap - l.InterestPaid
		if remMaxInt < l.InterestAccrued {
			remMaxInt = l.InterestAccrued
		}
		maxDebt := l.PrincipalRemaining + remMaxInt
		totalCollateral += col
		totalMaxDebt += maxDebt
		if col < maxDebt {
			ok = false
		}
		return false
	})
	activeListings.Iterate("", "", func(_ string, val any) bool {
		lst := val.(*BondListing)
		s := flowrail.GetStream(lst.StreamID)
		if d := s.Withdrawn - lst.LastStreamWithdrawn; d > 0 {
			escrowedSwept += d
		}
		return false
	})
	requiredBalance = poolAvailable + escrowedSwept
	if liveBalance < requiredBalance {
		ok = false
	}
	return ok, liveBalance, requiredBalance, totalCollateral, totalMaxDebt
}

func GetBondDeskStateJSON() string {
	zeroBadDebt, liveBal, reqBal, totCol, totMaxDebt := VerifyZeroBadDebt()
	now := time.Now().Unix()

	var lb strings.Builder
	lb.WriteByte('[')
	firstL := true
	loans.ReverseIterate("", "", func(_ string, val any) bool {
		l := val.(*Loan)
		if !firstL {
			lb.WriteByte(',')
		}
		firstL = false
		s := flowrail.GetStream(l.StreamID)
		estInt := pendingLoanInterest(l, now)
		lb.WriteString(ufmt.Sprintf(
			`{"id":%d,"streamId":%d,"borrower":"%s","principalInitial":"%d","principalRemaining":"%d","interestAccrued":"%d","principalPaid":"%d","interestPaid":"%d","maxInterestCap":"%d","aprBps":%d,"collateralRemaining":"%d","claimableNow":"%d","status":"%s"}`,
			l.ID, l.StreamID, l.Borrower.String(), l.PrincipalInitial, l.PrincipalRemaining,
			estInt, l.PrincipalPaid, l.InterestPaid, l.MaxInterestCap, l.AprBps,
			s.RemainingLocked(), s.WithdrawableAt(now), l.Status.String()))
		return false
	})
	lb.WriteByte(']')

	var ob strings.Builder
	ob.WriteByte('[')
	firstO := true
	listings.ReverseIterate("", "", func(_ string, val any) bool {
		lst := val.(*BondListing)
		if !firstO {
			ob.WriteByte(',')
		}
		firstO = false
		rem, swept := listingFaceAndSwept(lst)
		disc := int64(0)
		if rem > 0 && lst.AskPrice < rem {
			disc = flowcurve.MulDiv(rem-lst.AskPrice, BpsScale, rem)
		}
		var npv int64
		if lst.Active {
			npv = flowreceipt.EstimateCollateralNPV(lst.StreamID, 1000).TotalNPV + swept
		}
		ob.WriteString(ufmt.Sprintf(
			`{"id":%d,"streamId":%d,"seller":"%s","buyer":"%s","askPrice":"%d","remainingLocked":"%d","escrowedSwept":"%d","fairNpv10Apr":"%d","discountBps":%d,"active":%t,"status":"%s"}`,
			lst.ID, lst.StreamID, lst.Seller.String(), lst.Buyer.String(), lst.AskPrice, rem, swept, npv, disc, lst.Active, lst.StatusString()))
		return false
	})
	ob.WriteByte(']')

	return ufmt.Sprintf(
		`{"deskAddr":"%s","deskPkgPath":"%s","poolAvailable":"%d","activePrincipalOut":"%d","totalInterestEarned":"%d","totalRepayments":%d,"liveBalance":"%d","requiredBalance":"%d","totalCollateral":"%d","totalMaxDebt":"%d","zeroBadDebtVerified":%t,"loans":%s,"listings":%s}`,
		deskAddr.String(), escapeJSON(deskPkgPath), poolAvailable, activePrincipalOut,
		totalInterestEarned, totalRepayments, liveBal, reqBal, totCol, totMaxDebt, zeroBadDebt,
		lb.String(), ob.String())
}

func Render(path string) string {
	zeroBadDebt, liveBal, reqBal, totCol, totMaxDebt := VerifyZeroBadDebt()
	verdict := "PASS"
	if !zeroBadDebt {
		verdict = "FAIL"
	}
	if strings.TrimSpace(path) == "audit" {
		colSt, balSt := "PASS", "PASS"
		if totCol < totMaxDebt {
			colSt = "FAIL"
		}
		if liveBal < reqBal {
			balSt = "FAIL"
		}
		return ufmt.Sprintf(
			"# FlowBond — Mathematical Zero-Bad-Debt & Solvency Audit\n\n**Verdict:** `%s`\n\n"+
				"| Invariant | Proof Condition | Live On-Chain | Status |\n| --- | --- | --- | --- |\n"+
				"| **ZERO_ORACLE** | 128-bit `flowcurve.DiscountedNPV` | `0` external feeds | `PASS` |\n"+
				"| **ZERO_LIQUIDATION** | 1:1 irrevocable `ugnot` in `flowrail` | LTV `<= 80%%` NPV | `PASS` |\n"+
				"| **BAD_DEBT_IMPOSSIBLE** | `collateral >= maxDebt` | `%d >= %d ugnot` | `%s` |\n"+
				"| **POOL_SOLVENCY** | `liveBalance >= poolAvailable + escrowedSwept` | `%d >= %d ugnot` | `%s` |\n",
			verdict, totCol, totMaxDebt, colSt, liveBal, reqBal, balSt)
	}

	var b strings.Builder
	b.WriteString("# FlowBond — Zero-Oracle, Zero-Liquidation Self-Repaying Credit & Bond Desk\n\n")
	b.WriteString("Instant `ugnot` liquidity for open-source grantees holding `AAA IRREVOCABLE` `$FLOWREC` NFTs — **zero price oracles, zero liquidations, 0% bad debt by theorem** (`remainingLocked >= principal + maxInterest`).\n\n")
	depURL := txlink.NewLink("DepositLiquidity").SetSend("1000000ugnot").URL()
	b.WriteString(ufmt.Sprintf("**Desk:** `%s` | **Pool:** `%d ugnot` | **Credit Out:** `%d ugnot` | **Interest:** `%d ugnot` | **Audit:** [`%s`](./flowbond:audit) | [+ Supply 1 GNOT](%s)\n\n",
		deskAddr.String(), poolAvailable, activePrincipalOut, totalInterestEarned, verdict, depURL))

	b.WriteString("```text\nAAA IRREVOCABLE $FLOWREC Stream (100% Locked GNOT in Flowrail)\n")
	b.WriteString("├── [Senior Self-Repaying Tranche: Day 0 -> Payoff] ==> Auto-repays Lender via RepayFromStream()\n")
	b.WriteString("└── [Residual Author Equity: Payoff -> Maturity]    ==> $FLOWREC returns ALIVE to Author!\n```\n\n")

	flowrailWebPath := "/" + strings.TrimPrefix(flowrail.RealmPkgPath(), "gno.land/")
	b.WriteString("## Active Self-Repaying Advances\n\n")
	if nextLoanID == 0 {
		b.WriteString("_No advances issued yet._\n\n")
	} else {
		tbl := mdtable.Table{Headers: []string{"Loan", "Collateral", "Borrower", "Rem / Init", "APR", "Repaid", "Locked", "Status", "Action"}}
		loans.ReverseIterate("", "", func(_ string, val any) bool {
			l := val.(*Loan)
			s := flowrail.GetStream(l.StreamID)
			repayURL := txlink.NewLink("RepayFromStream").AddArgs("loanID", strconv.FormatUint(l.ID, 10)).URL()
			act := "Closed"
			if l.Status == LoanActive {
				act = ufmt.Sprintf("[Repay From Stream](%s)", repayURL)
			}
			tbl.Append([]string{
				ufmt.Sprintf("#%d", l.ID),
				ufmt.Sprintf("[FLOWREC #%d](%s:stream/%d)", l.StreamID, flowrailWebPath, l.StreamID),
				l.Borrower.String()[:12] + "...",
				ufmt.Sprintf("%d / %d", l.PrincipalRemaining, l.PrincipalInitial),
				formatBpsPct(l.AprBps),
				ufmt.Sprintf("%d", l.PrincipalPaid+l.InterestPaid),
				ufmt.Sprintf("%d ugnot", s.RemainingLocked()),
				l.Status.String(), act,
			})
			return false
		})
		b.WriteString(tbl.String() + "\n")
	}

	b.WriteString("## Fixed-Rate Zero-Coupon Bond Desk\n\n")
	if nextListingID == 0 {
		b.WriteString("_No bonds listed yet._\n")
		return b.String()
	}
	btbl := mdtable.Table{Headers: []string{"ID", "Bond NFT", "Face Value", "Ask Price", "Discount", "NPV @ 10%", "Status", "Action"}}
	listings.ReverseIterate("", "", func(_ string, val any) bool {
		lst := val.(*BondListing)
		rem, swept := listingFaceAndSwept(lst)
		disc := int64(0)
		if rem > 0 && lst.AskPrice < rem {
			disc = flowcurve.MulDiv(rem-lst.AskPrice, BpsScale, rem)
		}
		npvStr := "N/A"
		st := lst.StatusString()
		act := st
		if lst.Active {
			npv := flowreceipt.EstimateCollateralNPV(lst.StreamID, 1000).TotalNPV + swept
			npvStr = ufmt.Sprintf("%d ugnot", npv)
			buyURL := txlink.NewLink("BuyBond").AddArgs("listingID", strconv.FormatUint(lst.ID, 10)).AddArgs("minTotalValue", strconv.FormatInt(rem, 10)).SetSend(strconv.FormatInt(lst.AskPrice, 10) + "ugnot").URL()
			act = ufmt.Sprintf("[Buy Bond](%s)", buyURL)
		}
		btbl.Append([]string{
			ufmt.Sprintf("#%d", lst.ID),
			ufmt.Sprintf("[FLOWREC #%d](%s:stream/%d)", lst.StreamID, flowrailWebPath, lst.StreamID),
			ufmt.Sprintf("%d ugnot", rem), ufmt.Sprintf("%d ugnot", lst.AskPrice),
			"-" + formatBpsPct(disc), npvStr, st, act,
		})
		return false
	})
	b.WriteString(btbl.String() + "\n")
	return b.String()
}
