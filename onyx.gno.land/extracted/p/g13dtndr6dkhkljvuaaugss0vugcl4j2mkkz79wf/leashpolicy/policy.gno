package leashpolicy

import (
	"errors"
	"time"
)

// Bounds. Ring sizes double as hard limits so the realm can never undercount.
const (
	MinWindowSecs   int64 = 60
	MaxWindowSecs   int64 = 30 * 24 * 3600  // 30 days
	MinTTLSecs      int64 = 60
	MaxTTLSecs      int64 = 365 * 24 * 3600 // 365 days
	MaxCap          int64 = 1_000_000_000_000_000 // 1e15 ugnot = 1e9 GNOT; 50*MaxCap fits in int64
	SpendRingSize         = 50
	DenialRingSize        = 20
	MaxTxPerWindowLimit   = SpendRingSize
	MaxTripAfter          = DenialRingSize
	MaxMemoRunes          = 64
)

var (
	ErrPerTxCap      = errors.New("leash: per_tx_cap must be in [1, MaxCap]")
	ErrWindowCap     = errors.New("leash: window_cap must be in [1, MaxCap]")
	ErrCapOrder      = errors.New("leash: per_tx_cap must be <= window_cap")
	ErrWindow        = errors.New("leash: window_secs must be in [60, 2592000]")
	ErrMaxTx         = errors.New("leash: max_tx_per_window must be in [1, 50]")
	ErrTripAfter     = errors.New("leash: trip_after must be in [1, 20]")
	ErrTTL           = errors.New("leash: ttl_secs must be in [60, 31536000]")
)

// Policy is the immutable rule set of a mandate.
type Policy struct {
	PerTxCap       int64
	WindowCap      int64
	Window         time.Duration
	MaxTxPerWindow int
	TripAfter      int
	Expires        time.Time
}

// NewPolicy validates raw inputs BEFORE any duration arithmetic (overflow-safe).
func NewPolicy(perTxCap, windowCap, windowSecs int64, maxTx, tripAfter int, ttlSecs int64, now time.Time) (Policy, error) {
	if perTxCap < 1 || perTxCap > MaxCap {
		return Policy{}, ErrPerTxCap
	}
	if windowCap < 1 || windowCap > MaxCap {
		return Policy{}, ErrWindowCap
	}
	if perTxCap > windowCap {
		return Policy{}, ErrCapOrder
	}
	if windowSecs < MinWindowSecs || windowSecs > MaxWindowSecs {
		return Policy{}, ErrWindow
	}
	if maxTx < 1 || maxTx > MaxTxPerWindowLimit {
		return Policy{}, ErrMaxTx
	}
	if tripAfter < 1 || tripAfter > MaxTripAfter {
		return Policy{}, ErrTripAfter
	}
	if ttlSecs < MinTTLSecs || ttlSecs > MaxTTLSecs {
		return Policy{}, ErrTTL
	}
	return Policy{
		PerTxCap:       perTxCap,
		WindowCap:      windowCap,
		Window:         time.Duration(windowSecs) * time.Second,
		MaxTxPerWindow: maxTx,
		TripAfter:      tripAfter,
		Expires:        now.Add(time.Duration(ttlSecs) * time.Second),
	}, nil
}
