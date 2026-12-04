package scoring

import (
	"errors"
	"strconv"
	"strings"
)

const (
	// UGNOTPerGNOT is the number of micro-GNOT in 1 GNOT.
	UGNOTPerGNOT int64 = 1_000_000
	// MaxTitleLength is the maximum rune/byte length for bounty titles.
	MaxTitleLength = 120
	// MaxURLLength is the maximum length for proof URLs.
	MaxURLLength = 240
)

// ReputationScore computes a deterministic on-chain reputation score for a builder.
//   - Each accepted win awards +100 base points.
//   - Each submission awards +10 participation points (capped at 50 participation points without wins).
//   - Every 1 GNOT earned awards +25 volume points (proportional down to 0.04 GNOT).
//   - Builders with >= 2 wins and >= 50% acceptance rate receive a +40 precision bonus.
func ReputationScore(wins, submissions int, totalEarnedUGNOT int64) int64 {
	if wins < 0 {
		wins = 0
	}
	if submissions < wins {
		submissions = wins
	}
	if totalEarnedUGNOT < 0 {
		totalEarnedUGNOT = 0
	}

	winPts := int64(wins) * 100

	participationPts := int64(submissions) * 10
	if wins == 0 && participationPts > 50 {
		participationPts = 50
	}

	// 25 points per 1,000,000 ugnot => 1 point per 40,000 ugnot
	volumePts := totalEarnedUGNOT / 40_000

	var precisionBonus int64
	if wins >= 2 && AcceptanceRatePct(wins, submissions) >= 50 {
		precisionBonus = 40
	}

	return winPts + participationPts + volumePts + precisionBonus
}

// AcceptanceRatePct returns integer acceptance rate in [0, 100].
func AcceptanceRatePct(wins, submissions int) int {
	if submissions <= 0 || wins <= 0 {
		return 0
	}
	if wins >= submissions {
		return 100
	}
	return (wins * 100) / submissions
}

// RankTier maps a reputation score to a human-readable builder tier.
func RankTier(score int64) string {
	switch {
	case score >= 1000:
		return "Mythic"
	case score >= 500:
		return "Grandmaster"
	case score >= 250:
		return "Veteran"
	case score >= 100:
		return "Builder"
	case score > 0:
		return "Apprentice"
	default:
		return "Newcomer"
	}
}

// FormatUGNOT formats a ugnot integer into a readable GNOT string (e.g. "1.25 GNOT").
func FormatUGNOT(amount int64) string {
	if amount == 0 {
		return "0 GNOT"
	}
	neg := false
	if amount < 0 {
		neg = true
		amount = -amount
	}
	whole := amount / UGNOTPerGNOT
	frac := amount % UGNOTPerGNOT

	var sb strings.Builder
	if neg {
		sb.WriteString("-")
	}
	sb.WriteString(strconv.FormatInt(whole, 10))
	if frac > 0 {
		fracStr := strconv.FormatInt(frac, 10)
		// Pad with leading zeros to 6 digits
		for len(fracStr) < 6 {
			fracStr = "0" + fracStr
		}
		// Trim trailing zeros
		fracStr = strings.TrimRight(fracStr, "0")
		sb.WriteString(".")
		sb.WriteString(fracStr)
	}
	sb.WriteString(" GNOT")
	return sb.String()
}

// ValidateTitle checks that a bounty title is non-empty and within length bounds.
func ValidateTitle(title string) error {
	trimmed := strings.TrimSpace(title)
	if len(trimmed) < 4 {
		return errors.New("title must be at least 4 characters")
	}
	if len(trimmed) > MaxTitleLength {
		return errors.New("title exceeds maximum length of 120 characters")
	}
	return nil
}

// ValidateProofURL checks that a submission proof URL uses https:// or gno.land/.
func ValidateProofURL(raw string) error {
	trimmed := strings.TrimSpace(raw)
	if len(trimmed) == 0 {
		return errors.New("proof URL cannot be empty")
	}
	if len(trimmed) > MaxURLLength {
		return errors.New("proof URL exceeds maximum length of 240 characters")
	}
	if !strings.HasPrefix(trimmed, "https://") && !strings.HasPrefix(trimmed, "gno.land/") {
		return errors.New("proof URL must start with https:// or gno.land/")
	}
	return nil
}
