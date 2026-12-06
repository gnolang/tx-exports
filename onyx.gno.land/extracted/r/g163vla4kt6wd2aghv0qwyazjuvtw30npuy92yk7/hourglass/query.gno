package hourglass

import (
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// GetStreamCount returns the total number of streams created in the vault.
func GetStreamCount() int64 {
	return totalStreams
}

// GetOverviewJSON returns protocol-wide metrics, vault solvency state, and
// current chain clock as a compact deterministic JSON object for web clients.
func GetOverviewJSON() string {
	height, now := runtimeInfo()
	bal := VaultBalance()
	liab := TrackedLiability()
	solvent := bal >= liab

	var b strings.Builder
	b.WriteString("{")
	b.WriteString(`"realmPath":`)
	writeJSONString(&b, realmPath)
	b.WriteString(`,"realmAddr":`)
	writeJSONString(&b, realmAddr.String())
	b.WriteString(`,"height":` + strconv.FormatInt(height, 10))
	b.WriteString(`,"now":` + strconv.FormatInt(now, 10))
	b.WriteString(`,"totalStreams":` + strconv.FormatInt(totalStreams, 10))
	b.WriteString(`,"activeStreams":` + strconv.FormatInt(activeCount, 10))
	b.WriteString(`,"totalDeposited":` + strconv.FormatInt(totalDeposited, 10))
	b.WriteString(`,"totalWithdrawn":` + strconv.FormatInt(totalWithdrawn, 10))
	b.WriteString(`,"totalRefunded":` + strconv.FormatInt(totalRefunded, 10))
	b.WriteString(`,"trackedLiability":` + strconv.FormatInt(liab, 10))
	b.WriteString(`,"vaultBalance":` + strconv.FormatInt(bal, 10))
	b.WriteString(`,"solvent":` + strconv.FormatBool(solvent))
	b.WriteString("}")
	return b.String()
}

// GetStreamJSON returns the full live state of stream `id` as JSON.
func GetStreamJSON(id uint64) string {
	s, ok := getStream(id)
	if !ok {
		return `{"error":"stream not found"}`
	}
	now := time.Now().Unix()
	var b strings.Builder
	writeStreamJSON(&b, s, now)
	return b.String()
}

// ListStreamsJSON returns up to `limit` (capped at 50) streams ordered newest
// first, starting at `offset`.
func ListStreamsJSON(offset int, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	now := time.Now().Unix()

	var b strings.Builder
	b.WriteString("[")
	skipped := 0
	written := 0

	streams.ReverseIterate("", "", func(_ string, v any) bool {
		if skipped < offset {
			skipped++
			return false
		}
		if written >= limit {
			return true
		}
		if written > 0 {
			b.WriteString(",")
		}
		writeStreamJSON(&b, v.(*Stream), now)
		written++
		return false
	})

	b.WriteString("]")
	return b.String()
}

// ListByAddressJSON returns all streams associated with `addrStr` filtered by
// role ("sender", "recipient", or "any"), ordered newest first (max 50).
func ListByAddressJSON(addrStr string, role string) string {
	addr := address(strings.TrimSpace(addrStr))
	if !addr.IsValid() {
		return "[]"
	}
	role = strings.ToLower(strings.TrimSpace(role))
	if role == "" {
		role = "any"
	}

	seen := avl.NewTree()
	collect := func(tree *avl.Tree) {
		prefix := addr.String() + "/"
		end := addr.String() + "0" // '/' is ASCII 47, '0' is ASCII 48
		tree.ReverseIterate(prefix, end, func(_ string, v any) bool {
			id := v.(uint64)
			seen.Set(streamKey(id), id)
			return false
		})
	}

	switch role {
	case "sender":
		collect(bySender)
	case "recipient":
		collect(byRecipient)
	default:
		collect(bySender)
		collect(byRecipient)
	}

	now := time.Now().Unix()
	var b strings.Builder
	b.WriteString("[")
	written := 0
	seen.ReverseIterate("", "", func(_ string, v any) bool {
		if written >= 50 {
			return true
		}
		s, ok := getStream(v.(uint64))
		if !ok {
			return false
		}
		if written > 0 {
			b.WriteString(",")
		}
		writeStreamJSON(&b, s, now)
		written++
		return false
	})
	b.WriteString("]")
	return b.String()
}

func writeStreamJSON(b *strings.Builder, s *Stream, now int64) {
	effNow := now
	if s.Canceled {
		effNow = s.CanceledAt
	}
	vested := s.VestedAt(now)
	claimable := s.ClaimableAt(now)
	remaining := s.RemainingLocked()
	refundable := s.RefundableIfCanceledAt(now)
	bps := s.Schedule.ProgressBps(effNow)

	b.WriteString("{")
	b.WriteString(`"id":` + strconv.FormatUint(s.ID, 10))
	b.WriteString(`,"sender":`)
	writeJSONString(b, s.Sender.String())
	b.WriteString(`,"recipient":`)
	writeJSONString(b, s.Recipient.String())
	b.WriteString(`,"label":`)
	writeJSONString(b, s.Label)
	b.WriteString(`,"total":` + strconv.FormatInt(s.Schedule.Total, 10))
	b.WriteString(`,"start":` + strconv.FormatInt(s.Schedule.Start, 10))
	b.WriteString(`,"cliff":` + strconv.FormatInt(s.Schedule.NormalizedCliff(), 10))
	b.WriteString(`,"end":` + strconv.FormatInt(s.Schedule.End, 10))
	b.WriteString(`,"shape":`)
	writeJSONString(b, string(s.Schedule.Shape))
	b.WriteString(`,"steps":` + strconv.FormatInt(s.Schedule.Steps, 10))
	b.WriteString(`,"withdrawn":` + strconv.FormatInt(s.Withdrawn, 10))
	b.WriteString(`,"vested":` + strconv.FormatInt(vested, 10))
	b.WriteString(`,"claimable":` + strconv.FormatInt(claimable, 10))
	b.WriteString(`,"remaining":` + strconv.FormatInt(remaining, 10))
	b.WriteString(`,"refundable":` + strconv.FormatInt(refundable, 10))
	b.WriteString(`,"progressBps":` + strconv.FormatInt(bps, 10))
	b.WriteString(`,"cancelable":` + strconv.FormatBool(s.Cancelable))
	b.WriteString(`,"canceled":` + strconv.FormatBool(s.Canceled))
	b.WriteString(`,"canceledAt":` + strconv.FormatInt(s.CanceledAt, 10))
	b.WriteString(`,"vestedAtCancel":` + strconv.FormatInt(s.VestedAtCancel, 10))
	b.WriteString(`,"createdAt":` + strconv.FormatInt(s.CreatedAt, 10))
	b.WriteString(`,"settled":` + strconv.FormatBool(s.Settled))
	b.WriteString(`,"status":`)
	writeJSONString(b, s.StatusAt(now))
	b.WriteString(`,"now":` + strconv.FormatInt(now, 10))
	b.WriteString("}")
}

func writeJSONString(b *strings.Builder, s string) {
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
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
				const hexDigits = "0123456789abcdef"
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[c>>4])
				b.WriteByte(hexDigits[c&0x0f])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
}
