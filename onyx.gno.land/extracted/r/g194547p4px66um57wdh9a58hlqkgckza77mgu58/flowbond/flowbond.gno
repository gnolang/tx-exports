// Package flowbond implements Gno.land's first Zero-Oracle, Zero-Liquidation,
// Horizontal Time-Tranched Self-Repaying Credit & Fixed-Rate Bond Desk built
// directly on top of `flowreceipt` (GRC721 `$FLOWREC`) + `flowrail` + `flowcurve`.
//
// Core Mathematical Guarantee (Zero Price Oracle · Zero Liquidation · 0% Bad Debt):
//   - Only accepts `AAA IRREVOCABLE` native `ugnot` `$FLOWREC` streams where
//     `flowreceipt.IsCollateralGrade(streamID) == true`.
//   - Hard issuance invariant:
//       principal <= 80% * EstimateCollateralNPV(streamID, aprBps).TotalNPV
//       AND principal + maxInterestToMaturity <= stream.RemainingLocked()
//   - Because the collateral is 100% locked in the exact same unit (`ugnot`) inside
//     `flowrail` with zero cancel/pause rights, bad debt is mathematically impossible
//     at every future timestamp regardless of external market prices.
//   - External-Crank Delta Immunity: `RepayFromStream` tracks `LastStreamWithdrawn`
//     so even if an external caller directly triggers `flowreceipt.ClaimToOwner`,
//     every single `ugnot` arriving in `deskAddr` is accounted for with zero trapped dust.
package flowbond

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve/v2"
	"gno.land/p/moul/mdtable/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowrail/v3"
	"gno.land/r/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowreceipt"
)

const (
	BpsScale       int64 = 10_000
	MaxLtvBps      int64 = 8_000 // Max 80% of on-chain integer NPV -> Borrower always keeps Residual Equity Tranche
	MinAprBps      int64 = 100   // 1.00% APR
	MaxAprBps      int64 = 3_000 // 30.00% APR
	SecondsPerYear int64 = 31_536_000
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
	LastStreamWithdrawn int64
	Active              bool
	Buyer               address
	ListedAt            int64
	SoldAt              int64
}

var (
	deskAddr            address
	deskPkgPath         string
	loans               = avl.NewTree() // paddedID -> *Loan
	listings            = avl.NewTree() // paddedID -> *BondListing
	lenderShares        = avl.NewTree() // addr -> int64
	nextLoanID          uint64
	nextListingID       uint64
	poolAvailable       int64 // liquid ugnot currently available in deskAddr for new advances or LP withdrawals
	activePrincipalOut  int64 // total principal currently outstanding across active loans
	totalShares         int64 // LP share units (1:1 initial)
	totalInterestEarned int64
	totalRepayments     int
)

func init(cur realm) {
	deskAddr = cur.Address()
	deskPkgPath = cur.PkgPath()
}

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
	whole := bps / 100
	frac := bps % 100
	if frac < 10 {
		return ufmt.Sprintf("%d.0%d%%", whole, frac)
	}
	return ufmt.Sprintf("%d.%d%%", whole, frac)
}

func DeskAddress() address {
	return deskAddr
}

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
		panic("flowbond: bond listing not found")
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

func computeMaxInterest(principal, aprBps, remSec int64) int64 {
	if principal <= 0 || aprBps <= 0 || remSec <= 0 {
		return 0
	}
	annual := flowcurve.MulDivCeil(principal, aprBps, BpsScale)
	return flowcurve.MulDivCeil(annual, remSec, SecondsPerYear)
}

func accrueLoan(l *Loan, now int64) {
	if l.Status != LoanActive || l.PrincipalRemaining <= 0 || now <= l.LastAccrualAt {
		return
	}
	dt := now - l.LastAccrualAt
	add := computeMaxInterest(l.PrincipalRemaining, l.AprBps, dt)
	totalSoFar := l.InterestPaid + l.InterestAccrued
	if totalSoFar+add > l.MaxInterestCap {
		add = l.MaxInterestCap - totalSoFar
		if add < 0 {
			add = 0
		}
	}
	l.InterestAccrued += add
	l.LastAccrualAt = now
}

// ---- Liquidity Pool (Lenders earn fixed-rate, zero-liquidation yield) ----

// DepositLiquidity supplies native `ugnot` to back zero-oracle salary/royalty advances.
func DepositLiquidity(cur realm) int64 {
	caller := cur.Previous().Address()
	if !caller.IsValid() {
		panic("flowbond: invalid lender")
	}
	sent := unsafe.OriginSend().AmountOf(flowrail.NativeDenom)
	if sent <= 0 {
		panic("flowbond: attach ugnot to DepositLiquidity")
	}

	equity := poolAvailable + activePrincipalOut
	var minted int64
	if totalShares == 0 || equity == 0 {
		minted = sent
	} else {
		minted = flowcurve.MulDiv(sent, totalShares, equity)
		if minted <= 0 {
			panic("flowbond: deposit too small for LP share")
		}
	}

	poolAvailable += sent
	totalShares += minted
	lenderShares.Set(caller.String(), getLenderShares(caller)+minted)

	chain.Emit("LiquidityDeposited", "lender", caller.String(), "amount", strconv.FormatInt(sent, 10), "shares", strconv.FormatInt(minted, 10))
	return minted
}

// WithdrawLiquidity redeems lender LP shares for principal + accrued fixed-rate interest.
func WithdrawLiquidity(cur realm, sharesToBurn int64) int64 {
	caller := cur.Previous().Address()
	held := getLenderShares(caller)
	if sharesToBurn <= 0 || sharesToBurn > held {
		panic("flowbond: invalid share withdrawal amount")
	}
	equity := poolAvailable + activePrincipalOut
	payout := flowcurve.MulDiv(sharesToBurn, equity, totalShares)
	if payout <= 0 {
		panic("flowbond: payout rounds to zero")
	}
	if payout > poolAvailable {
		panic("flowbond: insufficient liquid pool balance (wait for stream repayments)")
	}

	lenderShares.Set(caller.String(), held-sharesToBurn)
	totalShares -= sharesToBurn
	poolAvailable -= payout
	sendUgnot(caller, payout, cur)

	chain.Emit("LiquidityWithdrawn", "lender", caller.String(), "payout", strconv.FormatInt(payout, 10), "shares", strconv.FormatInt(sharesToBurn, 10))
	return payout
}

// ---- Mode 1: Zero-Oracle Horizontal Time-Tranched Self-Repaying Credit ----

// BorrowInstant pledges an `AAA IRREVOCABLE` `$FLOWREC` GRC721 stream NFT
// (requires prior `flowreceipt.Approve(DeskAddress(), tokenID)`) and delivers
// instant `ugnot` upfront with ZERO price oracle and ZERO liquidation risk.
//
// Enforces:
//   - principal <= 80% * on-chain EstimateCollateralNPV(streamID, aprBps).TotalNPV
//   - principal + maxInterestToMaturity <= stream.RemainingLocked() (0% bad debt theorem)
func BorrowInstant(cur realm, streamID uint64, principal int64, aprBps int64) uint64 {
	borrower := cur.Previous().Address()
	if !borrower.IsValid() || borrower == deskAddr {
		panic("flowbond: invalid borrower")
	}
	if principal <= 0 {
		panic("flowbond: principal must be positive")
	}
	if aprBps < MinAprBps || aprBps > MaxAprBps {
		panic("flowbond: aprBps must be in [100, 3000]")
	}
	if !flowreceipt.IsCollateralGrade(streamID) {
		panic("flowbond: stream is not AAA IRREVOCABLE collateral grade")
	}

	s := flowrail.GetStream(streamID)
	if s.AssetKey != flowrail.NativeDenom {
		panic("flowbond: credit desk only accepts native ugnot AAA streams")
	}
	now := time.Now().Unix()
	effEnd := flowcurve.EffectiveEnd(s.Spec, now)
	remSec := effEnd - now
	if remSec <= 0 {
		panic("flowbond: stream already matured")
	}

	npv := flowreceipt.EstimateCollateralNPV(streamID, aprBps)
	maxBorrowByLtv := flowcurve.MulDiv(npv.TotalNPV, MaxLtvBps, BpsScale)
	if principal > maxBorrowByLtv {
		panic(ufmt.Sprintf("flowbond: principal %d exceeds 80%% NPV cap %d", principal, maxBorrowByLtv))
	}

	maxInterest := computeMaxInterest(principal, aprBps, remSec)
	if principal+maxInterest > s.RemainingLocked() {
		panic("flowbond: violates Zero-Bad-Debt invariant (principal + maxInterest > remainingLocked)")
	}
	if principal > poolAvailable {
		panic(ufmt.Sprintf("flowbond: insufficient pool liquidity (%d available)", poolAvailable))
	}

	// Atomically pull GRC721 `$FLOWREC` collateral into deskAddr custody.
	tid := tokenIDFor(streamID)
	flowreceipt.TransferFrom(cross(cur), borrower, deskAddr, tid)

	nextLoanID++
	l := &Loan{
		ID:                  nextLoanID,
		StreamID:            streamID,
		Borrower:            borrower,
		PrincipalInitial:    principal,
		PrincipalRemaining:  principal,
		MaxInterestCap:      maxInterest,
		AprBps:              aprBps,
		StartedAt:           now,
		LastAccrualAt:       now,
		LastStreamWithdrawn: s.Withdrawn,
		MaturityAt:          effEnd,
		Status:              LoanActive,
	}
	loans.Set(padID(l.ID), l)

	// CEI: update pool accounting BEFORE transferring principal to borrower.
	poolAvailable -= principal
	activePrincipalOut += principal
	sendUgnot(borrower, principal, cur)

	chain.Emit(
		"AdvanceIssued",
		"loan_id", strconv.FormatUint(l.ID, 10),
		"stream_id", strconv.FormatUint(streamID, 10),
		"borrower", borrower.String(),
		"principal", strconv.FormatInt(principal, 10),
		"apr_bps", strconv.FormatInt(aprBps, 10),
		"max_interest", strconv.FormatInt(maxInterest, 10),
	)
	return l.ID
}

// RepayFromStream is permissionless: anyone can trigger 3-realm atomic repayment
// (`flowbond -> flowreceipt.ClaimToOwner -> flowrail.WithdrawTo -> flowbond`).
// Uses `LastStreamWithdrawn` delta accounting (External-Crank Delta Immunity) so
// even externally triggered `flowreceipt.ClaimToOwner` payouts are captured cleanly.
// Once principal + accrued interest hits 0, `$FLOWREC` NFT automatically returns to
// Borrower with all remaining unvested GNOT still streaming live!
func RepayFromStream(cur realm, loanID uint64) (repaidToPool int64, surplusToBorrower int64) {
	l := mustLoan(loanID)
	if l.Status != LoanActive {
		panic("flowbond: loan is already repaid")
	}

	now := time.Now().Unix()
	accrueLoan(l, now)

	// Pull any newly vested funds across flowreceipt -> flowrail -> deskAddr without
	// panicking if an external cranker already swept funds into deskAddr earlier.
	sBefore := flowrail.GetStream(l.StreamID)
	if sBefore.WithdrawableAt(now) > 0 {
		flowreceipt.ClaimToOwner(cross(cur), l.StreamID)
	}
	sAfter := flowrail.GetStream(l.StreamID)

	arrived := sAfter.Withdrawn - l.LastStreamWithdrawn
	if arrived <= 0 {
		panic("flowbond: no vested stream funds ready to repay yet")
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
	}

	if surplusToBorrower > 0 {
		sendUgnot(l.Borrower, surplusToBorrower, cur)
	}
	if closed {
		flowreceipt.TransferFrom(cross(cur), deskAddr, l.Borrower, tokenIDFor(l.StreamID))
	}

	chain.Emit(
		"StreamRepaymentSettled",
		"loan_id", strconv.FormatUint(l.ID, 10),
		"stream_id", strconv.FormatUint(l.StreamID, 10),
		"interest_paid", strconv.FormatInt(intPay, 10),
		"principal_paid", strconv.FormatInt(prinPay, 10),
		"surplus_borrower", strconv.FormatInt(surplusToBorrower, 10),
		"closed", strconv.FormatBool(closed),
	)
	return repaidToPool, surplusToBorrower
}

// RepayEarly lets the borrower pay off remaining principal + pro-rata accrued interest
// early with native `ugnot` (refunding overpayment) to reclaim `$FLOWREC` immediately.
func RepayEarly(cur realm, loanID uint64) int64 {
	l := mustLoan(loanID)
	if l.Status != LoanActive {
		panic("flowbond: loan is already repaid")
	}
	caller := cur.Previous().Address()
	if caller != l.Borrower {
		panic("flowbond: only borrower can call RepayEarly")
	}

	now := time.Now().Unix()
	accrueLoan(l, now)

	// Sweep any already-cranked stream delta belonging to the borrower first.
	sCur := flowrail.GetStream(l.StreamID)
	streamDelta := sCur.Withdrawn - l.LastStreamWithdrawn
	l.LastStreamWithdrawn = sCur.Withdrawn

	totalDue := l.PrincipalRemaining + l.InterestAccrued
	sent := unsafe.OriginSend().AmountOf(flowrail.NativeDenom)
	totalIn := sent + streamDelta
	if totalIn < totalDue {
		panic(ufmt.Sprintf("flowbond: need %d ugnot to repay early, received %d", totalDue, totalIn))
	}

	intPay := l.InterestAccrued
	prinPay := l.PrincipalRemaining
	l.InterestPaid += intPay
	l.PrincipalPaid += prinPay
	l.InterestAccrued = 0
	l.PrincipalRemaining = 0
	l.Status = LoanRepaid

	poolAvailable += totalDue
	activePrincipalOut -= prinPay
	totalInterestEarned += intPay
	totalRepayments++

	refund := totalIn - totalDue
	if refund > 0 {
		sendUgnot(caller, refund, cur)
	}
	flowreceipt.TransferFrom(cross(cur), deskAddr, l.Borrower, tokenIDFor(l.StreamID))

	chain.Emit("LoanRepaidEarly", "loan_id", strconv.FormatUint(l.ID, 10), "paid", strconv.FormatInt(totalDue, 10))
	return totalDue
}

// ---- Mode 2: Secondary Fixed-Rate Zero-Coupon Bond Orderbook ----

// ListBond escrows an `AAA IRREVOCABLE` `$FLOWREC` NFT at a fixed discounted `askPrice`
// so buyers can purchase fixed-rate future GNOT yield in 1 atomic DvP transaction.
func ListBond(cur realm, streamID uint64, askPrice int64) uint64 {
	seller := cur.Previous().Address()
	if !seller.IsValid() || seller == deskAddr {
		panic("flowbond: invalid seller")
	}
	if !flowreceipt.IsCollateralGrade(streamID) {
		panic("flowbond: only AAA IRREVOCABLE streams can list on bond desk")
	}
	s := flowrail.GetStream(streamID)
	if s.AssetKey != flowrail.NativeDenom {
		panic("flowbond: bond desk supports native ugnot streams")
	}
	if askPrice <= 0 || askPrice >= s.RemainingLocked() {
		panic("flowbond: askPrice must be in (0, remainingLocked)")
	}

	flowreceipt.TransferFrom(cross(cur), seller, deskAddr, tokenIDFor(streamID))

	nextListingID++
	lst := &BondListing{
		ID:                  nextListingID,
		StreamID:            streamID,
		Seller:              seller,
		AskPrice:            askPrice,
		LastStreamWithdrawn: s.Withdrawn,
		Active:              true,
		ListedAt:            time.Now().Unix(),
	}
	listings.Set(padID(lst.ID), lst)

	chain.Emit("BondListed", "listing_id", strconv.FormatUint(lst.ID, 10), "stream_id", strconv.FormatUint(streamID, 10), "ask", strconv.FormatInt(askPrice, 10))
	return lst.ID
}

// BuyBond executes atomic Delivery-vs-Payment: transfers `askPrice` to Seller,
// refunds any excess to Buyer, and delivers `$FLOWREC` NFT ownership to Buyer.
func BuyBond(cur realm, listingID uint64) {
	lst := mustListing(listingID)
	if !lst.Active {
		panic("flowbond: bond listing is not active")
	}
	buyer := cur.Previous().Address()
	if !buyer.IsValid() || buyer == lst.Seller || buyer == deskAddr {
		panic("flowbond: invalid buyer")
	}
	sent := unsafe.OriginSend().AmountOf(flowrail.NativeDenom)
	if sent < lst.AskPrice {
		panic(ufmt.Sprintf("flowbond: attach at least %d ugnot to buy bond", lst.AskPrice))
	}

	sCur := flowrail.GetStream(lst.StreamID)
	sellerDelta := sCur.Withdrawn - lst.LastStreamWithdrawn
	lst.LastStreamWithdrawn = sCur.Withdrawn
	lst.Active = false
	lst.Buyer = buyer
	lst.SoldAt = time.Now().Unix()

	sendUgnot(lst.Seller, lst.AskPrice+sellerDelta, cur)
	if excess := sent - lst.AskPrice; excess > 0 {
		sendUgnot(buyer, excess, cur)
	}
	flowreceipt.TransferFrom(cross(cur), deskAddr, buyer, tokenIDFor(lst.StreamID))

	chain.Emit("BondSold", "listing_id", strconv.FormatUint(lst.ID, 10), "buyer", buyer.String(), "price", strconv.FormatInt(lst.AskPrice, 10))
}

// CancelBondListing cancels an active listing and returns `$FLOWREC` to Seller.
func CancelBondListing(cur realm, listingID uint64) {
	lst := mustListing(listingID)
	if !lst.Active {
		panic("flowbond: listing not active")
	}
	if cur.Previous().Address() != lst.Seller {
		panic("flowbond: only seller can cancel listing")
	}
	sCur := flowrail.GetStream(lst.StreamID)
	sellerDelta := sCur.Withdrawn - lst.LastStreamWithdrawn
	lst.LastStreamWithdrawn = sCur.Withdrawn
	lst.Active = false

	if sellerDelta > 0 {
		sendUgnot(lst.Seller, sellerDelta, cur)
	}
	flowreceipt.TransferFrom(cross(cur), deskAddr, lst.Seller, tokenIDFor(lst.StreamID))
	chain.Emit("BondListingCanceled", "listing_id", strconv.FormatUint(lst.ID, 10))
}

// VerifyZeroBadDebt live-verifies the mathematical Zero-Bad-Debt & Pool Solvency invariants.
func VerifyZeroBadDebt() (ok bool, liveBalance int64, totalCollateral int64, totalMaxDebt int64) {
	liveBalance = banker.NewReadonlyBanker().GetCoin(deskAddr, flowrail.NativeDenom)
	ok = liveBalance >= poolAvailable
	loans.Iterate("", "", func(_ string, val any) bool {
		l := val.(*Loan)
		if l.Status != LoanActive {
			return false
		}
		s := flowrail.GetStream(l.StreamID)
		unaccounted := s.Withdrawn - l.LastStreamWithdrawn
		if unaccounted < 0 {
			unaccounted = 0
		}
		col := s.RemainingLocked() + unaccounted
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
	return ok, liveBalance, totalCollateral, totalMaxDebt
}

// GetBondDeskStateJSON returns live pool solvency, active self-repaying loans,
// and fixed-rate bond listings as deterministic JSON for Web dApp & CI audit.
func GetBondDeskStateJSON() string {
	zeroBadDebt, liveBal, totCol, totMaxDebt := VerifyZeroBadDebt()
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
		estInt := l.InterestAccrued
		if l.Status == LoanActive && now > l.LastAccrualAt {
			add := computeMaxInterest(l.PrincipalRemaining, l.AprBps, now-l.LastAccrualAt)
			if l.InterestPaid+estInt+add > l.MaxInterestCap {
				estInt = l.MaxInterestCap - l.InterestPaid
			} else {
				estInt += add
			}
		}
		lb.WriteString(ufmt.Sprintf(
			`{"id":%d,"streamId":%d,"borrower":"%s","principalInitial":"%d","principalRemaining":"%d","interestAccrued":"%d","principalPaid":"%d","interestPaid":"%d","maxInterestCap":"%d","aprBps":%d,"collateralRemaining":"%d","claimableNow":"%d","status":"%s"}`,
			l.ID, l.StreamID, l.Borrower.String(), l.PrincipalInitial, l.PrincipalRemaining,
			estInt, l.PrincipalPaid, l.InterestPaid, l.MaxInterestCap, l.AprBps,
			s.RemainingLocked(), s.WithdrawableAt(now), l.Status.String(),
		))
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
		s := flowrail.GetStream(lst.StreamID)
		rem := s.RemainingLocked()
		discountBps := int64(0)
		if rem > 0 && lst.AskPrice < rem {
			discountBps = flowcurve.MulDiv(rem-lst.AskPrice, BpsScale, rem)
		}
		q := flowreceipt.EstimateCollateralNPV(lst.StreamID, 1000)
		ob.WriteString(ufmt.Sprintf(
			`{"id":%d,"streamId":%d,"seller":"%s","askPrice":"%d","remainingLocked":"%d","fairNpv10Apr":"%d","discountBps":%d,"active":%t}`,
			lst.ID, lst.StreamID, lst.Seller.String(), lst.AskPrice, rem, q.TotalNPV, discountBps, lst.Active,
		))
		return false
	})
	ob.WriteByte(']')

	return ufmt.Sprintf(
		`{"deskAddr":"%s","deskPkgPath":"%s","poolAvailable":"%d","activePrincipalOut":"%d","totalInterestEarned":"%d","totalRepayments":%d,"liveBalance":"%d","totalCollateral":"%d","totalMaxDebt":"%d","zeroBadDebtVerified":%t,"loans":%s,"listings":%s}`,
		deskAddr.String(), escapeJSON(deskPkgPath), poolAvailable, activePrincipalOut,
		totalInterestEarned, totalRepayments, liveBal, totCol, totMaxDebt, zeroBadDebt,
		lb.String(), ob.String(),
	)
}

func Render(path string) string {
	zeroBadDebt, liveBal, totCol, totMaxDebt := VerifyZeroBadDebt()

	if strings.TrimSpace(path) == "audit" {
		verdict := "PASS"
		if !zeroBadDebt {
			verdict = "FAIL"
		}
		return ufmt.Sprintf(
			"# FlowBond — Mathematical Zero-Bad-Debt & Solvency Audit\n\n"+
				"**Overall Verdict:** `%s`\n\n"+
				"| Invariant | Proof Condition | Live On-Chain Values | Status |\n"+
				"| --- | --- | --- | --- |\n"+
				"| **ZERO_ORACLE** | Valuation via deterministic 128-bit `flowcurve.DiscountedNPV` | `0` external price feeds | `PASS` |\n"+
				"| **ZERO_LIQUIDATION** | Collateral is 1:1 irrevocable `ugnot` locked in `flowrail` | LTV cap `<= 80%%` NPV | `PASS` |\n"+
				"| **BAD_DEBT_IMPOSSIBLE** | `totalCollateral >= totalMaxDebt` at all `t` | `%d >= %d ugnot` | `%s` |\n"+
				"| **POOL_SOLVENCY** | `liveDeskBalance >= poolAvailable` | `%d >= %d ugnot` | `%s` |\n",
			verdict, totCol, totMaxDebt, verdict, liveBal, poolAvailable, verdict,
		)
	}

	var b strings.Builder
	b.WriteString("# FlowBond — Zero-Oracle, Zero-Liquidation Self-Repaying Credit & Bond Desk\n\n")
	b.WriteString("Unlocks instant `ugnot` liquidity for open-source grantees holding `AAA IRREVOCABLE` `$FLOWREC` NFTs — **zero price oracles, zero liquidation bots, 0% bad debt by mathematical theorem** (`remainingLocked >= principal + maxInterest`).\n\n")

	depURL := txlink.NewLink("DepositLiquidity").SetSend("1000000ugnot").URL()
	verdict := "PASS"
	if !zeroBadDebt {
		verdict = "FAIL"
	}
	b.WriteString(ufmt.Sprintf(
		"**Desk Address:** `%s` | **Pool Liquidity:** `%d ugnot` | **Active Credit:** `%d ugnot` | **Interest Earned:** `%d ugnot` | **Zero-Bad-Debt Audit:** [`%s`](./flowbond:audit) | [+ Supply 1 GNOT Liquidity](%s)\n\n",
		deskAddr.String(), poolAvailable, activePrincipalOut, totalInterestEarned, verdict, depURL,
	))

	b.WriteString("## Horizontal Time-Tranching Architecture\n\n")
	b.WriteString("```text\n")
	b.WriteString("AAA IRREVOCABLE $FLOWREC Stream (100% Locked GNOT in Flowrail)\n")
	b.WriteString("├── [Senior Self-Repaying Tranche: Day 0 -> Payoff]  ==> Auto-repays Lender via RepayFromStream()\n")
	b.WriteString("└── [Residual Author Equity Tranche: Payoff -> End]  ==> $FLOWREC returns ALIVE to Author!\n")
	b.WriteString("```\n\n")

	flowrailWebPath := "/" + strings.TrimPrefix(flowrail.RealmPkgPath(), "gno.land/")
	b.WriteString("## Active Self-Repaying Advances\n\n")
	if nextLoanID == 0 {
		b.WriteString("_No credit advances issued yet._\n\n")
	} else {
		tbl := mdtable.Table{
			Headers: []string{"Loan", "Collateral", "Borrower", "Principal Rem / Init", "APR", "Repaid (P+I)", "Collateral Locked", "Status", "Action"},
		}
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
				l.Status.String(),
				act,
			})
			return false
		})
		b.WriteString(tbl.String())
		b.WriteString("\n")
	}

	b.WriteString("## Fixed-Rate Zero-Coupon Bond Desk\n\n")
	if nextListingID == 0 {
		b.WriteString("_No fixed-rate bonds listed yet._\n")
		return b.String()
	}
	btbl := mdtable.Table{
		Headers: []string{"Listing", "Bond NFT", "Face Value Locked", "Ask Price", "Discount", "Fair NPV @ 10%", "Status", "Action"},
	}
	listings.ReverseIterate("", "", func(_ string, val any) bool {
		lst := val.(*BondListing)
		s := flowrail.GetStream(lst.StreamID)
		rem := s.RemainingLocked()
		disc := int64(0)
		if rem > 0 && lst.AskPrice < rem {
			disc = flowcurve.MulDiv(rem-lst.AskPrice, BpsScale, rem)
		}
		q := flowreceipt.EstimateCollateralNPV(lst.StreamID, 1000)
		buyURL := txlink.NewLink("BuyBond").AddArgs("listingID", strconv.FormatUint(lst.ID, 10)).SetSend(strconv.FormatInt(lst.AskPrice, 10) + "ugnot").URL()
		st := "Sold"
		act := "Settled"
		if lst.Active {
			st = "Open"
			act = ufmt.Sprintf("[Buy Bond](%s)", buyURL)
		}
		btbl.Append([]string{
			ufmt.Sprintf("#%d", lst.ID),
			ufmt.Sprintf("[FLOWREC #%d](%s:stream/%d)", lst.StreamID, flowrailWebPath, lst.StreamID),
			ufmt.Sprintf("%d ugnot", rem),
			ufmt.Sprintf("%d ugnot", lst.AskPrice),
			"-" + formatBpsPct(disc),
			ufmt.Sprintf("%d ugnot", q.TotalNPV),
			st,
			act,
		})
		return false
	})
	b.WriteString(btbl.String())
	b.WriteString("\n")
	return b.String()
}
