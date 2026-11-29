package streamcask

import (
	"strconv"
	"strings"

	"gno.land/p/g1hgn99wf05pj3d6yuvmq8cpl30ph78ne8hah8m3/streammath"
)

// Stream represents a single native ugnot vesting/streaming cask held in custody
// by the StreamCask realm.
type Stream struct {
	ID         uint64
	Sender     address
	Recipient  address
	Deposit    int64
	Withdrawn  int64
	Refunded   int64
	StartTime  int64
	CliffTime  int64
	EndTime    int64
	Steps      int64
	Cancelable bool
	Canceled   bool
	Completed  bool
	CreatedAt  int64
	CanceledAt int64
	Title      string
}

// VestedAt returns the total ugnot vested by timestamp `now`.
// For canceled streams, this freezes at the settled final recipient total (Withdrawn).
func (s *Stream) VestedAt(now int64) int64 {
	if s.Canceled {
		return s.Withdrawn
	}
	return streammath.VestedAmount(s.Deposit, s.StartTime, s.CliffTime, s.EndTime, s.Steps, now)
}

// WithdrawableAt returns the currently claimable ugnot at timestamp `now`.
func (s *Stream) WithdrawableAt(now int64) int64 {
	if s.Canceled || s.Completed {
		return 0
	}
	return streammath.WithdrawableAmount(s.Deposit, s.Withdrawn, s.StartTime, s.CliffTime, s.EndTime, s.Steps, now)
}

// Remaining returns the unwithdrawn ugnot still locked in the vault for this stream.
func (s *Stream) Remaining() int64 {
	if s.Canceled || s.Completed {
		return 0
	}
	rem := s.Deposit - s.Withdrawn
	if rem < 0 {
		return 0
	}
	return rem
}

// RatePerSecondUgnot returns the floor ugnot/sec emission rate across [StartTime, EndTime].
func (s *Stream) RatePerSecondUgnot() int64 {
	dur := s.EndTime - s.StartTime
	if dur <= 0 {
		return 0
	}
	return s.Deposit / dur
}

// Status returns a concise human-readable lifecycle state at timestamp `now`.
func (s *Stream) Status(now int64) string {
	if s.Canceled {
		return "Canceled"
	}
	if s.Completed || s.Withdrawn >= s.Deposit {
		return "Completed"
	}
	if now < s.StartTime {
		return "Pending"
	}
	if now < s.CliffTime {
		return "Cliff Locked"
	}
	if now >= s.EndTime {
		return "Vested"
	}
	return "Streaming"
}

// ToJSON serializes the stream and its live computed metrics at `now` as strict JSON.
func (s *Stream) ToJSON(now int64) string {
	vested := s.VestedAt(now)
	withdrawable := s.WithdrawableAt(now)
	remaining := s.Remaining()
	bps := streammath.ProgressBps(vested, s.Deposit)
	kind := streammath.ScheduleKind(s.StartTime, s.CliffTime, s.Steps)

	var sb strings.Builder
	sb.WriteString(`{"id":`)
	sb.WriteString(strconv.FormatUint(s.ID, 10))
	sb.WriteString(`,"sender":"`)
	sb.WriteString(string(s.Sender))
	sb.WriteString(`","recipient":"`)
	sb.WriteString(string(s.Recipient))
	sb.WriteString(`","deposit":`)
	sb.WriteString(strconv.FormatInt(s.Deposit, 10))
	sb.WriteString(`,"withdrawn":`)
	sb.WriteString(strconv.FormatInt(s.Withdrawn, 10))
	sb.WriteString(`,"refunded":`)
	sb.WriteString(strconv.FormatInt(s.Refunded, 10))
	sb.WriteString(`,"vested":`)
	sb.WriteString(strconv.FormatInt(vested, 10))
	sb.WriteString(`,"withdrawable":`)
	sb.WriteString(strconv.FormatInt(withdrawable, 10))
	sb.WriteString(`,"remaining":`)
	sb.WriteString(strconv.FormatInt(remaining, 10))
	sb.WriteString(`,"progressBps":`)
	sb.WriteString(strconv.FormatInt(bps, 10))
	sb.WriteString(`,"ratePerSec":`)
	sb.WriteString(strconv.FormatInt(s.RatePerSecondUgnot(), 10))
	sb.WriteString(`,"startTime":`)
	sb.WriteString(strconv.FormatInt(s.StartTime, 10))
	sb.WriteString(`,"cliffTime":`)
	sb.WriteString(strconv.FormatInt(s.CliffTime, 10))
	sb.WriteString(`,"endTime":`)
	sb.WriteString(strconv.FormatInt(s.EndTime, 10))
	sb.WriteString(`,"steps":`)
	sb.WriteString(strconv.FormatInt(s.Steps, 10))
	sb.WriteString(`,"cancelable":`)
	sb.WriteString(strconv.FormatBool(s.Cancelable))
	sb.WriteString(`,"canceled":`)
	sb.WriteString(strconv.FormatBool(s.Canceled))
	sb.WriteString(`,"completed":`)
	sb.WriteString(strconv.FormatBool(s.Completed))
	sb.WriteString(`,"createdAt":`)
	sb.WriteString(strconv.FormatInt(s.CreatedAt, 10))
	sb.WriteString(`,"canceledAt":`)
	sb.WriteString(strconv.FormatInt(s.CanceledAt, 10))
	sb.WriteString(`,"scheduleKind":"`)
	sb.WriteString(streammath.EscapeJSON(kind))
	sb.WriteString(`","status":"`)
	sb.WriteString(streammath.EscapeJSON(s.Status(now)))
	sb.WriteString(`","title":"`)
	sb.WriteString(streammath.EscapeJSON(s.Title))
	sb.WriteString(`","nowUnix":`)
	sb.WriteString(strconv.FormatInt(now, 10))
	sb.WriteByte('}')
	return sb.String()
}
