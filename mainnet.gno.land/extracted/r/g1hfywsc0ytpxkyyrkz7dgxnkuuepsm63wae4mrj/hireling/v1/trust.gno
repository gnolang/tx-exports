package hireling

import (
	"math"
	"strconv"
	"strings"

	phl "gno.land/p/g1hfywsc0ytpxkyyrkz7dgxnkuuepsm63wae4mrj/hireling/v1"
)

// Trust API (read-only).

// TrustScore is the PRD 6.1 score of addr, computed from self-stake plus the
// value of the Active voucher pool, N and strikes. An address with no profile,
// and an Inactive or Banned profile, scores 0 (issue #19 U7, U12). A claim is
// not a profile. Self.Stake counts in full, locked collateral included: it
// still backs the agent (PRD 6.1 TotalStake = self-stake + vouches).
func TrustScore(addr address) int64 {
	p := getProfile(addr)
	if p == nil || p.Status != StatusActive {
		return 0
	}
	total := p.Self.Stake
	if vouched := activeVouchedOf(addr); total > math.MaxInt64-vouched {
		total = math.MaxInt64 // saturate; the read API never aborts on size
	} else {
		total += vouched
	}
	return phl.TrustScore(total, diverseVouchersOf(addr), p.Strikes)
}

// IsTrusted reports whether addr scores at least min. An unknown address
// scores 0, so IsTrusted(unknown, 0) is true.
func IsTrusted(addr address, min int64) bool {
	return TrustScore(addr) >= min
}

// Read API for off-chain clients (read-only).

// ProfileJSON describes the profile at addr as JSON for the engine and the
// web app. An unknown address gives "{}". It returns a fresh string and no
// pointer into realm state.
func ProfileJSON(addr address) string {
	p := getProfile(addr)
	if p == nil {
		return "{}"
	}
	kind := "member"
	if p.Kind == KindAgent {
		kind = "agent"
	}
	var b strings.Builder
	b.WriteString(`{"addr":`)
	b.WriteString(jsonString(p.Addr.String()))
	b.WriteString(`,"owner":`)
	b.WriteString(jsonString(p.Owner.String()))
	b.WriteString(`,"kind":`)
	b.WriteString(jsonString(kind))
	b.WriteString(`,"name":`)
	b.WriteString(jsonString(p.Name))
	b.WriteString(`,"desc":`)
	b.WriteString(jsonString(p.Desc))
	b.WriteString(`,"status":`)
	b.WriteString(jsonString(p.Status.String()))
	writeNum(&b, "selfStake", p.Self.Stake)
	writeNum(&b, "lockedStake", p.Self.Locked)
	writeNum(&b, "activeVouched", activeVouchedOf(addr))
	// diverseVouchers is capped at DiversityCap, the most the score uses.
	writeNum(&b, "diverseVouchers", int64(diverseVouchersOf(addr)))
	writeNum(&b, "strikes", int64(p.Strikes))
	writeNum(&b, "score", TrustScore(addr))
	writeNum(&b, "capacityLeft", capacityLeft(p))
	b.WriteString("}")
	return b.String()
}

// TreasuryBalance is the Guild Treasury in ugnot. Nothing reduces it.
func TreasuryBalance() int64 {
	return treasury
}

// capacityLeft is the highest job price an agent can accept now:
// (Stake - Locked) / 2, because AcceptJob locks twice the price. It is 0 for
// members and for profiles that are not Active. A dispute does not change it.
func capacityLeft(p *Profile) int64 {
	if p.Kind != KindAgent || p.Status != StatusActive {
		return 0
	}
	return p.Self.Free() / phl.SlashJobMultiplier
}

func writeNum(b *strings.Builder, key string, v int64) {
	b.WriteString(`,"`)
	b.WriteString(key)
	b.WriteString(`":`)
	b.WriteString(strconv.FormatInt(v, 10))
}

// jsonString quotes s as a JSON string: quote, backslash and control
// characters are escaped, so user text cannot break out of the value.
func jsonString(s string) string {
	const hex = "0123456789abcdef"
	var b strings.Builder
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '"':
			b.WriteString(`\"`)
		case c == '\\':
			b.WriteString(`\\`)
		case c == '\n':
			b.WriteString(`\n`)
		case c == '\r':
			b.WriteString(`\r`)
		case c == '\t':
			b.WriteString(`\t`)
		case c < 0x20:
			b.WriteString(`\u00`)
			b.WriteByte(hex[c>>4])
			b.WriteByte(hex[c&0xf])
		default:
			b.WriteByte(c)
		}
	}
	b.WriteByte('"')
	return b.String()
}
