package flowrail

import (
	"strconv"
	"strings"

	"gno.land/p/g194547p4px66um57wdh9a58hlqkgckza77mgu58/flowcurve"
	"gno.land/p/nt/ufmt/v0"
)

const (
	NativeDenom   = "ugnot"
	MaxBatch      = 50
	MaxMemoLen    = 160
	MaxSplitDepth = uint8(3)
	BpsScale      = int64(10_000)
)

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
	ID           uint64
	ParentID     uint64 // non-zero if created via SplitStream
	SplitDepth   uint8  // bounded by MaxSplitDepth to prevent cancel-griefing fanout
	Sender       address
	Recipient    address
	AssetKey     string // "ugnot" or canonical grc20reg key
	Symbol       string
	Decimals     int
	Spec         flowcurve.CurveSpec
	Withdrawn    int64
	Refunded     int64
	SplitOut     int64 // reallocated into child streams via SplitStream
	Status       Status
	Cancelable   bool
	Pausable     bool
	Transferable bool
	CreatedAt    int64
	CanceledAt   int64
	Memo         string
}

// AssetAudit tracks exact global conservation-of-funds per asset.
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
	if s.Status == StatusCanceled || s.Status == StatusSplit {
		return s.Withdrawn
	}
	if s.Status == StatusDepleted {
		return s.Spec.Deposit
	}
	return flowcurve.VestedAt(s.Spec, now)
}

// WithdrawableAt returns the currently claimable amount for this stream at now.
func (s *Stream) WithdrawableAt(now int64) int64 {
	if s.Status == StatusCanceled || s.Status == StatusDepleted || s.Status == StatusSplit {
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
		tb.WriteString(ufmt.Sprintf(
			`{"index":%d,"unlockAt":%d,"amount":"%d","requireApproval":%t,"approved":%t}`,
			i, tr.UnlockAt, tr.Amount, tr.RequireApproval, tr.Approved,
		))
	}
	tb.WriteByte(']')

	return ufmt.Sprintf(
		`{"id":%d,"parentId":%d,"splitDepth":%d,"sender":"%s","recipient":"%s","assetKey":"%s","symbol":"%s","decimals":%d,`+
			`"curveKind":%d,"curveName":"%s","deposit":"%d","withdrawn":"%d","refunded":"%d","splitOut":"%d",`+
			`"remainingLocked":"%d","vestedNow":"%d","withdrawableNow":"%d","flowRatePerSec":"%d","progressBps":%d,`+
			`"start":%d,"end":%d,"effectiveEnd":%d,"cliff":%d,"cliffAmount":"%d","power":%d,`+
			`"pausedAt":%d,"totalPaused":%d,"status":%d,"statusName":"%s",`+
			`"cancelable":%t,"pausable":%t,"transferable":%t,"createdAt":%d,"canceledAt":%d,`+
			`"memo":"%s","tranches":%s,"chainNow":%d}`,
		s.ID, s.ParentID, s.SplitDepth, s.Sender.String(), s.Recipient.String(),
		escapeJSON(s.AssetKey), escapeJSON(s.Symbol), s.Decimals,
		uint8(s.Spec.Kind), s.Spec.Kind.String(),
		s.Spec.Deposit, s.Withdrawn, s.Refunded, s.SplitOut,
		s.RemainingLocked(), s.VestedAt(now), s.WithdrawableAt(now),
		flowcurve.FlowRatePerSec(s.Spec, now), s.ProgressBps(now),
		s.Spec.Start, s.Spec.End, flowcurve.EffectiveEnd(s.Spec, now),
		s.Spec.Cliff, s.Spec.CliffAmount, s.Spec.Power,
		s.Spec.PausedAt, s.Spec.TotalPaused, uint8(s.Status), s.Status.String(),
		s.Cancelable, s.Pausable, s.Transferable, s.CreatedAt, s.CanceledAt,
		escapeJSON(s.Memo), tb.String(), now,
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
	// Trim trailing zeros for clean readability while keeping at least 2 digits.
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
