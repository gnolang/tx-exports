package imara

import (
	"chain"
	"chain/runtime"
	"strconv"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/council/v1"
)

// Team controls (Kene, 28 Dec 2026). The price speed limit is a setting of
// the oracle realm, under the same team keys.
//: a 2-of-3 council of team keys, settings
// only inside the hard limits below, a 48-hour wait before a change applies,
// and an at-once path only for changes that can only make things safer.
// Nothing here can mint IMD, move anyone's GNOT or IMD, change a loan, or set
// the price.

const (
	BlocksPerHour        int64 = 942 // about 3.82 s a block (SavingsBlocksPerYear / 8,760)
	ChangeDelayBlocks    int64 = 48 * BlocksPerHour
	ProposalExpiryBlocks int64 = 14 * 24 * BlocksPerHour
	PauseMaxBlocks       int64 = 7 * 24 * BlocksPerHour
	PauseCooldownBlocks  int64 = 14 * 24 * BlocksPerHour // a signer may start one pause per 14 days
	ExecutionWindowBlocks int64 = 72 * BlocksPerHour     // a matured change must be applied within 3 days
	CouncilThreshold           = 2
)

// Setting keys a proposal may name.
const (
	KeyMCR           = "mcr_bps"
	KeyBorrowFee     = "borrow_fee_bps"
	KeyRedemptionFee = "redemption_fee_bps"
	KeyTreasuryShare = "treasury_share_bps"
	KeyTreasury      = "treasury"
	KeyDebtCap       = "debt_cap"
	KeyBrake         = "brake_bps"
	KeyAddSigner     = "add_signer"
	KeyRemoveSigner  = "remove_signer"
	KeyThreshold     = "threshold"
	KeyUnpause       = "unpause"
)

// Hard limits, in basis points (10,000 = 100%).
const (
	MinMCRBps            uint64 = 15_000
	MaxMCRBps            uint64 = 25_000
	MaxMCRRaiseBps       uint64 = 1_000
	MaxBorrowFeeBps      uint64 = 500
	MinRedemptionFeeBps  uint64 = 25
	MaxRedemptionFeeBps  uint64 = 500
	MaxTreasuryShareBps  uint64 = 3_000
	MaxBrakeBps          uint64 = 30_000
	DefaultBrakeBps      uint64 = 20_000            // 200%
	DefaultDebtCap       uint64 = 20_000_000_000    // $20,000 of IMD at launch
	DefaultTreasuryBps   uint64 = 2_000             // 20% of each fee
)

var (
	board *council.Council

	mcrBps           uint64
	borrowFeeBps     uint64
	redemptionFeeBps uint64
	treasuryShareBps uint64
	treasury         address
	debtCap          uint64
	brakeBps         uint64

	pausedUntil int64
	lastPauseBy avl.Tree // signer -> height of the last pause they started
	lastPauseEnd int64   // when the last pause ends (or ended)
)

func resetControls(signers []address) {
	board = council.New(signers, CouncilThreshold, ProposalExpiryBlocks)
	mcrBps, borrowFeeBps, redemptionFeeBps = MCRBps, BorrowFeeBps, RedemptionFeeBps
	treasuryShareBps, treasury = DefaultTreasuryBps, address(TreasuryAddress)
	debtCap = DefaultDebtCap
	brakeBps = DefaultBrakeBps
	pausedUntil = 0
	lastPauseBy = avl.Tree{}
	lastPauseEnd = 0
	resetRisk()
	resetVesting()
}

// --- reads ---------------------------------------------------------------

func MCR() uint64                  { return mcrBps }
func BorrowFee() uint64            { return borrowFeeBps }
func RedemptionFee() uint64        { return redemptionFeeBps }
func TreasuryShare() uint64        { return treasuryShareBps }
func Treasury() address            { return treasury }
func DebtCap() uint64              { return debtCap }
func Brake() uint64                { return brakeBps }
func CouncilSigners() []address    { return board.Signers() }
func CouncilThresholdNow() int     { return board.Threshold() }
func ProposalCount() uint64        { return board.Count() }
func GetProposal(id uint64) (council.Proposal, bool) { return board.Get(id) }

func Paused() bool { return pausedUntil != 0 && runtime.ChainHeight() <= pausedUntil }
func PausedUntil() int64 {
	if !Paused() {
		return 0
	}
	return pausedUntil
}

// withinCap refuses new debt that would take total IMD debt above the cap.
// Repaying, closing and liquidating never check it.
func withinCap(extra uint64) {
	if totalDebt > debtCap || extra > debtCap-totalDebt {
		panic(ErrDebtCap)
	}
}

func requireNotPaused() {
	if Paused() {
		panic(ErrPaused)
	}
}

// --- pause ---------------------------------------------------------------

// Pause lets any one signer stop new loans, more borrowing and collateral
// withdrawals at once. It ends by itself after PauseMaxBlocks; ending it early
// needs the council (KeyUnpause). A pause cannot be renewed while it runs, and
// each signer may start one pause per PauseCooldownBlocks, so one key alone
// cannot keep the system paused.
func Pause(cur realm) {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	now := runtime.ChainHeight()
	if Paused() {
		panic(ErrPaused)
	}
	if v := lastPauseBy.Get(string(who)); v != nil && now-v.(int64) < PauseCooldownBlocks {
		panic(ErrPauseCooldown)
	}
	// And no new pause for 7 days after any pause ends, so two keys cannot chain them.
	if lastPauseEnd > 0 && now <= lastPauseEnd+PauseMaxBlocks {
		panic(ErrPauseCooldown)
	}
	lastPauseBy.Set(string(who), now)
	pausedUntil = now + PauseMaxBlocks
	lastPauseEnd = pausedUntil
	chain.Emit("paused", "by", string(who), "until", strconv.FormatInt(pausedUntil, 10))
}

// --- proposals -----------------------------------------------------------

func requireSigner(who address) {
	if !board.IsSigner(who) {
		panic(ErrNotSigner)
	}
}

func ProposeChange(cur realm, key string, value uint64, addr address) uint64 {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	validateChange(key, value, addr)
	id := board.Propose(who, key, value, addr, runtime.ChainHeight())
	chain.Emit("council_propose", "id", u(id), "by", string(who), "key", key,
		"value", u(value), "addr", string(addr), "delay_blocks", strconv.FormatInt(requiredDelay(key, value, addr), 10))
	return id
}

func ApproveChange(cur realm, id uint64) {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	board.Approve(who, id, runtime.ChainHeight())
	chain.Emit("council_approve", "id", u(id), "by", string(who))
}

func CancelChange(cur realm, id uint64) {
	noSend(cur)
	who := cur.Previous().Address()
	requireSigner(who)
	done := board.Cancel(who, id, runtime.ChainHeight())
	chain.Emit("council_cancel_vote", "id", u(id), "by", string(who), "cancelled", strconv.FormatBool(done))
}

// ExecuteChange applies an approved proposal once its wait is over, within
// ExecutionWindowBlocks after that. Only a signer may apply it; the wait is
// checked again against today's settings, and the value against the limits.
func ExecuteChange(cur realm, id uint64) {
	noSend(cur)
	requireSigner(cur.Previous().Address())
	p, ok := board.Get(id)
	if !ok {
		panic(ErrNoProposal)
	}
	validateChange(p.Key, p.Value, p.Addr)
	p = board.Take(id, runtime.ChainHeight(), requiredDelay(p.Key, p.Value, p.Addr), ExecutionWindowBlocks)
	applyChange(p.Key, p.Value, p.Addr)
	chain.Emit("council_execute", "id", u(id), "key", p.Key, "value", u(p.Value), "addr", string(p.Addr))
}

func validateChange(key string, value uint64, addr address) {
	switch key {
	case KeyMCR:
		inRange(value, MinMCRBps, MaxMCRBps)
		if value > brakeBps {
			panic(ErrBadSetting)
		}
		// A raise of at most 10 points per change, so no single change makes a
		// large part of the book liquidatable at once.
		if value > mcrBps && value-mcrBps > MaxMCRRaiseBps {
			panic(ErrMCRStep)
		}
	case KeyBrake:
		inRange(value, MinMCRBps, MaxBrakeBps)
		if value < mcrBps {
			panic(ErrBadSetting)
		}
	case KeyBorrowFee:
		inRange(value, 0, MaxBorrowFeeBps)
	case KeyRedemptionFee:
		inRange(value, MinRedemptionFeeBps, MaxRedemptionFeeBps)
	case KeyTreasuryShare:
		inRange(value, 0, MaxTreasuryShareBps)
	case KeyDebtCap:
		inRange(value, 0, maxAmount)
	case KeyTreasury, KeyAddSigner:
		if addr == "" || !addr.IsValid() {
			panic(ErrBadSetting)
		}
	case KeyRemoveSigner:
		requireSigner(addr)
	case KeyThreshold:
		inRange(value, CouncilThreshold, uint64(len(board.Signers())))
	case KeyUnpause:
	default:
		panic(ErrBadSetting)
	}
}

func inRange(v, lo, hi uint64) {
	if v < lo || v > hi {
		panic(ErrBadSetting)
	}
}

// requiredDelay is zero only for changes that can only make things safer:
// lowering the cap, removing a signer, ending a pause. Everything else waits.
func requiredDelay(key string, value uint64, addr address) int64 {
	switch key {
	case KeyDebtCap:
		if value <= debtCap {
			return 0
		}
	case KeyRemoveSigner, KeyUnpause:
		return 0
	}
	return ChangeDelayBlocks
}

func applyChange(key string, value uint64, addr address) {
	switch key {
	case KeyMCR:
		mcrBps = value
	case KeyBorrowFee:
		borrowFeeBps = value
	case KeyRedemptionFee:
		redemptionFeeBps = value
	case KeyTreasuryShare:
		treasuryShareBps = value
	case KeyTreasury:
		treasury = addr
	case KeyDebtCap:
		debtCap = value
	case KeyBrake:
		brakeBps = value
	case KeyAddSigner:
		board.AddSigner(addr, runtime.ChainHeight())
	case KeyRemoveSigner:
		board.RemoveSigner(addr, runtime.ChainHeight())
	case KeyThreshold:
		board.SetThreshold(int(value), runtime.ChainHeight())
	case KeyUnpause:
		pausedUntil = 0
		lastPauseEnd = runtime.ChainHeight()
		chain.Emit("unpaused")
	}
}
