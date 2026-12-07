// Package guildrules provides stateless, reusable bounty escrow math,
// reputation tier derivation, input validation, and safe JSON/Markdown
// escaping primitives for guild and marketplace realms on Gno.land.
package guildrules

import (
	"strconv"
	"strings"
)

const (
	MinQuestRewardUgnot int64 = 100000 // 0.1 GNOT minimum escrow
	MaxHearthFeeBps     int64 = 1000   // 10.00% hard cap on protocol fee
)

// SplitPayout divides an escrowed ugnot bounty into hunter net payout and
// tavern hearth treasury fee (in basis points, 100 bps = 1%).
func SplitPayout(totalUgnot int64, feeBps int64) (int64, int64) {
	if totalUgnot <= 0 {
		panic("guildrules: totalUgnot must be positive")
	}
	if feeBps < 0 || feeBps > MaxHearthFeeBps {
		panic("guildrules: feeBps out of bounds (0..1000)")
	}
	fee := (totalUgnot * feeBps) / 10000
	net := totalUgnot - fee
	return net, fee
}

// ComputeTier derives an adventurer's guild rank from verified deliveries,
// cumulative ugnot earned, and average rating scaled by 10 (e.g. 48 = 4.8/5).
func ComputeTier(completed int, earnedUgnot int64, avgRatingX10 int) string {
	if completed >= 5 && earnedUgnot >= 25000000 && avgRatingX10 >= 45 {
		return "Ember Legend"
	}
	if completed >= 3 && earnedUgnot >= 8000000 && avgRatingX10 >= 40 {
		return "Master Artisan"
	}
	if completed >= 1 && earnedUgnot >= 100000 {
		return "Journeyman"
	}
	return "Apprentice"
}

// RenderBadge formats a guild tier badge for gnoweb Markdown views.
func RenderBadge(tier string) string {
	switch tier {
	case "Ember Legend":
		return "[Ember Legend]"
	case "Master Artisan":
		return "[Master Artisan]"
	case "Journeyman":
		return "[Journeyman]"
	default:
		return "[Apprentice]"
	}
}

// ValidateBountySpec returns an error reason if quest inputs violate guild rules.
func ValidateBountySpec(title, category, criteria string, rewardUgnot int64) string {
	t := strings.TrimSpace(title)
	if len(t) < 4 || len(t) > 96 {
		return "quest title must be 4..96 characters"
	}
	switch category {
	case "Realm", "Tooling", "Security", "Frontend", "AI-MCP":
	default:
		return "category must be Realm, Tooling, Security, Frontend, or AI-MCP"
	}
	c := strings.TrimSpace(criteria)
	if len(c) < 6 || len(c) > 360 {
		return "acceptance criteria must be 6..360 characters"
	}
	if rewardUgnot < MinQuestRewardUgnot {
		return "escrow reward below minimum (100000 ugnot)"
	}
	return ""
}

// FormatGnot renders ugnot as human-readable decimal GNOT (e.g. "12.50 GNOT").
func FormatGnot(ugnot int64) string {
	neg := ""
	v := ugnot
	if v < 0 {
		neg = "-"
		v = -v
	}
	whole := v / 1000000
	cent := (v % 1000000) / 10000
	centStr := strconv.FormatInt(cent, 10)
	if cent < 10 {
		centStr = "0" + centStr
	}
	return neg + strconv.FormatInt(whole, 10) + "." + centStr + " GNOT"
}

// EscapeJSON safely escapes strings for deterministic JSON rendering inside Render().
func EscapeJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		ch := s[i]
		switch ch {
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
			if ch >= 0x20 {
				b.WriteByte(ch)
			}
		}
	}
	return b.String()
}

// EscapeMD strips pipe and newline chars so Markdown tables in gnoweb cannot break.
func EscapeMD(s string) string {
	r := strings.ReplaceAll(s, "|", "/")
	r = strings.ReplaceAll(r, "\n", " ")
	return strings.ReplaceAll(r, "\r", "")
}
