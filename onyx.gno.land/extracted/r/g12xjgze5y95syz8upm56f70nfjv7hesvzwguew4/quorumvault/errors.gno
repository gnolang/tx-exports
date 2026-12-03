package quorumvault

import (
	"strconv"
	"strings"
)

const (
	MaxVaultMembers = 20
	MaxStoredEvents = 100
)

func require(cond bool, msg string) {
	if !cond {
		panic(msg)
	}
}

// assertDirectUserCall ensures functions reading unsafe.OriginSend() are invoked
// directly by an EOA (maketx call) rather than an intermediate realm or maketx run,
// preventing phantom OriginSend envelope accounting attacks.
func assertDirectUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 12 {
		return s
	}
	return strings.Repeat("0", 12-len(s)) + s
}

func parseMembersCSV(csv string, creator address) []address {
	raw := strings.Split(csv, ",")
	out := make([]address, 0, len(raw)+1)

	if creator.IsValid() {
		out = append(out, creator)
	}

	for _, item := range raw {
		trimmed := strings.TrimSpace(item)
		if trimmed == "" {
			continue
		}
		addr := address(trimmed)
		require(addr.IsValid(), "invalid member address: "+trimmed)
		if !hasAddress(out, addr) {
			out = append(out, addr)
		}
	}

	require(len(out) > 0, "at least one valid member required")
	require(len(out) <= MaxVaultMembers, "exceeds maximum vault members (20)")
	return out
}

func parseStrictMembersCSV(csv string) []address {
	raw := strings.Split(csv, ",")
	out := make([]address, 0, len(raw))
	for _, item := range raw {
		trimmed := strings.TrimSpace(item)
		if trimmed == "" {
			continue
		}
		addr := address(trimmed)
		require(addr.IsValid(), "invalid member address: "+trimmed)
		if !hasAddress(out, addr) {
			out = append(out, addr)
		}
	}
	require(len(out) > 0, "at least one valid member required")
	require(len(out) <= MaxVaultMembers, "exceeds maximum vault members (20)")
	return out
}

func hasAddress(list []address, target address) bool {
	for _, a := range list {
		if a == target {
			return true
		}
	}
	return false
}

// mulDivFloor computes floor((total * elapsed) / duration) for non-negative int64 values
// with zero intermediate int64 overflow even for multi-billion GNOT multi-year streams.
func mulDivFloor(total, elapsed, duration int64) int64 {
	require(duration > 0, "duration must be positive")
	if total <= 0 || elapsed <= 0 {
		return 0
	}
	if elapsed >= duration {
		return total
	}
	q := total / duration
	r := total % duration
	return q*elapsed + mulModDiv(r, elapsed, duration)
}

// mulModDiv computes floor((r * elapsed) / duration) where 0 <= r < duration and 0 <= elapsed < duration
// keeping all intermediate integers strictly bounded by `duration`.
func mulModDiv(r, elapsed, duration int64) int64 {
	var accQuot int64
	var accRem int64
	a := r
	b := elapsed

	for b > 0 {
		if (b & 1) == 1 {
			if accRem >= duration-a {
				accQuot++
				accRem -= (duration - a)
			} else {
				accRem += a
			}
		}
		b >>= 1
		if b > 0 {
			if a >= duration-a {
				accQuot += b
				a -= (duration - a)
			} else {
				a += a
			}
		}
	}
	return accQuot
}
