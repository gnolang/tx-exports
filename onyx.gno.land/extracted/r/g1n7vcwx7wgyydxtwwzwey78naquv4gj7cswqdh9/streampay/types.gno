package streampay

import (
	"time"

	sp "gno.land/p/g1n7vcwx7wgyydxtwwzwey78naquv4gj7cswqdh9/streampay"
)

const (
	DenomUGNOT     = "ugnot"
	MaxTitleLen    = 100
	MinDurationSec = 60                  // 1 minute
	MaxDurationSec = 10 * 365 * 24 * 3600 // 10 years
	MaxStartDelay  = 365 * 24 * 3600      // 1 year
	MaxSplitCount  = 20
)

type StreamStatus string

const (
	StatusStreaming StreamStatus = "STREAMING"
	StatusCompleted StreamStatus = "COMPLETED"
	StatusCanceled  StreamStatus = "CANCELED"
)

// Stream represents a continuous linear ugnot payment stream with optional cliff.
type Stream struct {
	ID            string
	SeqNum        uint64
	Title         string
	Sender        address
	Recipient     address
	TotalAmount   int64
	Withdrawn     int64
	Refunded      int64
	StartTime     int64 // unix seconds
	CliffTime     int64 // unix seconds (== StartTime if no cliff)
	EndTime       int64 // unix seconds
	Cancelable    bool
	Status        StreamStatus
	CreatedAt     int64
	CanceledAt    int64
	TopUpCount    int
	SplitGroupID  string
}

// VestedAt returns total ugnot vested by timestamp nowUnix.
func (s *Stream) VestedAt(nowUnix int64) int64 {
	if s.Status == StatusCanceled {
		return s.TotalAmount - s.Refunded
	}
	if s.Status == StatusCompleted {
		return s.TotalAmount
	}
	return sp.VestedAmount(s.TotalAmount, s.StartTime, s.CliffTime, s.EndTime, nowUnix)
}

// ClaimableAt returns the amount currently withdrawable by Recipient at nowUnix.
func (s *Stream) ClaimableAt(nowUnix int64) int64 {
	if s.Status != StatusStreaming {
		return 0
	}
	v := s.VestedAt(nowUnix)
	if v <= s.Withdrawn {
		return 0
	}
	return v - s.Withdrawn
}

// RemainingLocked returns ugnot still held in escrow by the realm for this stream.
func (s *Stream) RemainingLocked() int64 {
	if s.Status != StatusStreaming {
		return 0
	}
	rem := s.TotalAmount - s.Withdrawn
	if rem < 0 {
		return 0
	}
	return rem
}

// DisplayPhase returns a human-friendly phase label for UI display.
func (s *Stream) DisplayPhase(nowUnix int64) string {
	if s.Status == StatusCanceled {
		return "CANCELED"
	}
	if s.Status == StatusCompleted || s.Withdrawn >= s.TotalAmount {
		return "COMPLETED"
	}
	if nowUnix < s.StartTime {
		return "SCHEDULED"
	}
	if s.CliffTime > s.StartTime && nowUnix < s.CliffTime {
		return "CLIFF_LOCKED"
	}
	if nowUnix >= s.EndTime {
		return "VESTED_CLAIMABLE"
	}
	return "STREAMING"
}

// AccountStats tracks on-chain streaming activity for any sender or recipient.
type AccountStats struct {
	Address          address
	StreamsCreated   int
	StreamsReceived  int
	TotalFunded      int64
	TotalWithdrawn   int64
	StreamsCanceled  int
	LastActiveUnix   int64
}

func nowUnix() int64 {
	return time.Now().Unix()
}
