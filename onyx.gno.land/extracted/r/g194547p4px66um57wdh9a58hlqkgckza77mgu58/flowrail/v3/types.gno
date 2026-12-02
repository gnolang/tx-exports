package flowrail

import (
	"strconv"
	"strings"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve/v2"
	"gno.land/p/nt/ufmt/v0"
)

const (
	NativeDenom         = "ugnot"
	MaxBatch            = 50
	MaxMemoLen          = 160
	MaxSplitDepth       = uint8(3)
	MaxCommitteeMembers = 15
	BpsScale            = int64(10_000)
	SecondsPerDay       = int64(86400)
	MaxBackdateSec      = int64(365 * 86400)
)

// EpochEntry records an asset's scheduled unlock mass for a specific UTC day (ts / 86400).
type EpochEntry struct {
	Day    int64
	Amount int64
}

// TrancheVotes records committee members who have approved a specific tranche.
type TrancheVotes struct {
	Voters []address
}

// StreamReceiver is a strongly-typed Gno v1.8.0 composable receiver hook.
// Any DeFi realm (Auto-DCA AMM, Self-Repaying Loan, Yield Splitter, Treasury Router)
// can register itself via RegisterReceiverHook to react atomically whenever a stream
// settles funds into its address — with zero ABI encoding and full CEI + reentrancy protection.
type StreamReceiver interface {
	OnStreamWithdraw(cur realm, streamID uint64, assetKey string, amount int64)
}

// StreamReceiverFunc is a Go http.HandlerFunc-style adapter allowing any realm
// to register a crossing function directly as a StreamReceiver hook.
type StreamReceiverFunc func(cur realm, streamID uint64, assetKey string, amount int64)

func (f StreamReceiverFunc) OnStreamWithdraw(cur realm, streamID uint64, assetKey string, amount int64) {
	f(cross(cur), streamID, assetKey, amount)
}

// Status represents the lifecycle state of a payment stream.
type Status uint8

const (
	StatusActive Status = iota
	StatusPaused
	StatusCanceled
	StatusDepleted
	StatusSplit
)

func (s Status) String() string {
	switch s {
	case StatusActive:
		return "Active"
	case StatusPaused:
		return "Paused"
	case StatusCanceled:
		return "Canceled"
	case StatusDepleted:
		return "Depleted"
	case StatusSplit:
		return "Split"
	default:
		return "Unknown"
	}
}

// Stream stores all immutable metadata, curve specification, and live
// accounting state for a single token stream.
type Stream struct {
	ID             uint64
	ParentID       uint64 // non-zero if created via SplitStream
	SplitDepth     uint8  // bounded by MaxSplitDepth to prevent cancel-griefing fanout
	Sender         address
	Recipient      address
	AssetKey       string // "ugnot" or canonical grc20reg key
	Symbol         string
	Decimals       int
	Spec           flowcurve.CurveSpec
	Withdrawn      int64
	Refunded       int64
	SplitOut       int64 // reallocated into child streams via SplitStream
	CanceledVested int64 // frozen vested ceiling at Cancel time (pull-claimable by recipient)
	Status         Status
	Cancelable     bool
	CancelDeadline int64 // 0 = anytime while cancelable; >0 = sender can cancel only while now <= CancelDeadline
	Pausable       bool
	Transferable   bool
	CreatedAt            int64
	CanceledAt           int64
	Memo                 string
	ApprovedOperator     address        // single-stream ERC-721-style operator for atomic 1-tx wraps/zaps
	DisableExternalCrank bool           // true when custodied by a wrapper vault (blocks WithdrawFor trapping funds in vaultAddr)
	CommitteeMembers     []address      // optional immutable M-of-N milestone committee (empty = single-sender mode)
	CommitteeThreshold int            // required unique committee votes per gated tranche
	TrancheApprovals   []TrancheVotes // per-tranche voter list when CommitteeMembers is set
	RateDeltaEntries   []EpochEntry   // recorded O(1) slope-delta daily emission contributions
	DiscreteEntries    []EpochEntry   // recorded O(1) discrete cliff/tranche/residual unlock mass
}

// AssetAudit tracks exact global conservation-of-funds per asset in O(1).
// Invariant: ActiveLocked == TotalDeposited - TotalWithdrawn - TotalRefunded
// and live on-chain realm balance >= ActiveLocked.
type AssetAudit struct {
	AssetKey       string
	Symbol         string
	Decimals       int
	TotalDeposited int64
	TotalWithdrawn int64
	TotalRefunded  int64
	ActiveLocked   int64
	StreamCount    uint64
}

// UnlockCalendar summarizes future scheduled token unlocks for an asset.
type UnlockCalendar struct {
	AssetKey      string
	Symbol        string
	Decimals      int
	ChainNow      int64
	ActiveStreams int
	TotalLocked   int64
	ClaimableNow  int64
	Next24h       int64
	Next7d        int64
	Next30d       int64
	Next90d       int64
	Beyond90d     int64
}

// RemainingLocked returns the exact amount currently held in custody by this stream.
func (s *Stream) RemainingLocked() int64 {
	rem := s.Spec.Deposit - s.Withdrawn - s.Refunded - s.SplitOut
	if rem < 0 {
		return 0
	}
	return rem
}

// VestedAt returns the cumulative vested amount for this stream at timestamp now.
func (s *Stream) VestedAt(now int64) int64 {
	if s.Status == StatusCanceled {
		return s.CanceledVested
	}
	if s.Status == StatusSplit {
		return s.Withdrawn
	}
	if s.Status == StatusDepleted {
		return s.Spec.Deposit
	}
	return flowcurve.VestedAt(s.Spec, now)
}

// WithdrawableAt returns the currently claimable amount for this stream at now.
// Note: Canceled streams remain pull-claimable for any vested-but-unwithdrawn
// balance (`CanceledVested - Withdrawn`) so Cancel can never be DoS'd by a recipient.
func (s *Stream) WithdrawableAt(now int64) int64 {
	if s.Status == StatusDepleted || s.Status == StatusSplit {
		return 0
	}
	vested := s.VestedAt(now)
	if vested <= s.Withdrawn {
		return 0
	}
	avail := vested - s.Withdrawn
	rem := s.RemainingLocked()
	if avail > rem {
		return rem
	}
	return avail
}

// ProgressBps returns vesting completion in basis points [0, 10000].
func (s *Stream) ProgressBps(now int64) int64 {
	if s.Spec.Deposit <= 0 {
		return 0
	}
	vested := s.VestedAt(now)
	if vested >= s.Spec.Deposit {
		return BpsScale
	}
	return flowcurve.MulDiv(vested, BpsScale, s.Spec.Deposit)
}

// Clone returns a deep copy of Stream so callers cannot mutate realm storage.
func (s *Stream) Clone() *Stream {
	cp := *s
	if len(s.Spec.Tranches) > 0 {
		cp.Spec.Tranches = make([]flowcurve.Tranche, len(s.Spec.Tranches))
		copy(cp.Spec.Tranches, s.Spec.Tranches)
	}
	if len(s.CommitteeMembers) > 0 {
		cp.CommitteeMembers = make([]address, len(s.CommitteeMembers))
		copy(cp.CommitteeMembers, s.CommitteeMembers)
	}
	if len(s.TrancheApprovals) > 0 {
		cp.TrancheApprovals = make([]TrancheVotes, len(s.TrancheApprovals))
		for i, tv := range s.TrancheApprovals {
			if len(tv.Voters) > 0 {
				cp.TrancheApprovals[i].Voters = make([]address, len(tv.Voters))
				copy(cp.TrancheApprovals[i].Voters, tv.Voters)
			}
		}
	}
	if len(s.RateDeltaEntries) > 0 {
		cp.RateDeltaEntries = make([]EpochEntry, len(s.RateDeltaEntries))
		copy(cp.RateDeltaEntries, s.RateDeltaEntries)
	}
	if len(s.DiscreteEntries) > 0 {
		cp.DiscreteEntries = make([]EpochEntry, len(s.DiscreteEntries))
		copy(cp.DiscreteEntries, s.DiscreteEntries)
	}
	return &cp
}

func escapeJSON(in string) string {
	var b strings.Builder
	for i := 0; i < len(in); i++ {
		c := in[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				b.WriteByte(' ')
			} else {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

func (s *Stream) ToJSON(now int64) string {
	var tb strings.Builder
	tb.WriteByte('[')
	for i, tr := range s.Spec.Tranches {
		if i > 0 {
			tb.WriteByte(',')
		}
		votes := 0
		if i < len(s.TrancheApprovals) {
			votes = len(s.TrancheApprovals[i].Voters)
		}
		tb.WriteString(ufmt.Sprintf(
			`{"index":%d,"unlockAt":%d,"amount":"%d","requireApproval":%t,"approved":%t,"approvalVotes":%d}`,
			i, tr.UnlockAt, tr.Amount, tr.RequireApproval, tr.Approved, votes,
		))
	}
	tb.WriteByte(']')

	var cb strings.Builder
	cb.WriteByte('[')
	for i, m := range s.CommitteeMembers {
		if i > 0 {
			cb.WriteByte(',')
		}
		cb.WriteString(`"` + m.String() + `"`)
	}
	cb.WriteByte(']')

	return ufmt.Sprintf(
		`{"id":%d,"parentId":%d,"splitDepth":%d,"sender":"%s","recipient":"%s","assetKey":"%s","symbol":"%s","decimals":%d,`+
			`"curveKind":%d,"curveName":"%s","deposit":"%d","withdrawn":"%d","refunded":"%d","splitOut":"%d",`+
			`"canceledVested":"%d","remainingLocked":"%d","vestedNow":"%d","withdrawableNow":"%d","flowRatePerSec":"%d","progressBps":%d,`+
			`"start":%d,"end":%d,"effectiveEnd":%d,"cliff":%d,"cliffAmount":"%d","power":%d,`+
			`"pausedAt":%d,"totalPaused":%d,"status":%d,"statusName":"%s",`+
			`"cancelable":%t,"cancelDeadline":%d,"pausable":%t,"transferable":%t,"disableExternalCrank":%t,"createdAt":%d,"canceledAt":%d,`+
			`"committeeThreshold":%d,"committeeMembers":%s,"memo":"%s","tranches":%s,"chainNow":%d}`,
		s.ID, s.ParentID, s.SplitDepth, s.Sender.String(), s.Recipient.String(),
		escapeJSON(s.AssetKey), escapeJSON(s.Symbol), s.Decimals,
		uint8(s.Spec.Kind), s.Spec.Kind.String(),
		s.Spec.Deposit, s.Withdrawn, s.Refunded, s.SplitOut,
		s.CanceledVested, s.RemainingLocked(), s.VestedAt(now), s.WithdrawableAt(now),
		flowcurve.FlowRatePerSec(s.Spec, now), s.ProgressBps(now),
		s.Spec.Start, s.Spec.End, flowcurve.EffectiveEnd(s.Spec, now),
		s.Spec.Cliff, s.Spec.CliffAmount, s.Spec.Power,
		s.Spec.PausedAt, s.Spec.TotalPaused, uint8(s.Status), s.Status.String(),
		s.Cancelable, s.CancelDeadline, s.Pausable, s.Transferable, s.DisableExternalCrank, s.CreatedAt, s.CanceledAt,
		s.CommitteeThreshold, cb.String(), escapeJSON(s.Memo), tb.String(), now,
	)
}

func (c UnlockCalendar) ToJSON() string {
	return ufmt.Sprintf(
		`{"assetKey":"%s","symbol":"%s","decimals":%d,"chainNow":%d,"activeStreams":%d,`+
			`"totalLocked":"%d","claimableNow":"%d","next24h":"%d","next7d":"%d","next30d":"%d","next90d":"%d","beyond90d":"%d"}`,
		escapeJSON(c.AssetKey), escapeJSON(c.Symbol), c.Decimals, c.ChainNow, c.ActiveStreams,
		c.TotalLocked, c.ClaimableNow, c.Next24h, c.Next7d, c.Next30d, c.Next90d, c.Beyond90d,
	)
}

func formatAmount(amount int64, decimals int, symbol string) string {
	if decimals <= 0 {
		return ufmt.Sprintf("%d %s", amount, symbol)
	}
	neg := amount < 0
	if neg {
		amount = -amount
	}
	scale := int64(1)
	for i := 0; i < decimals; i++ {
		scale *= 10
	}
	whole := amount / scale
	frac := amount % scale
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < decimals {
		fracStr = "0" + fracStr
	}
	trimmed := strings.TrimRight(fracStr, "0")
	if len(trimmed) < 2 && decimals >= 2 {
		trimmed = fracStr[:2]
	}
	prefix := ""
	if neg {
		prefix = "-"
	}
	if trimmed == "" {
		return ufmt.Sprintf("%s%d %s", prefix, whole, symbol)
	}
	return ufmt.Sprintf("%s%d.%s %s", prefix, whole, trimmed, symbol)
}
