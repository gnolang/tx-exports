// Package escrow defines amount and deadline rules for fixed-price milestones.
package escrow

const (
	Day           int64 = 86400
	ReviewWindow  int64 = 7 * Day
	DisputeWindow int64 = 14 * Day
	MaxAmount     int64 = 1_000_000_000_000
)

func ValidTerms(amount int64, milestones int, now int64, deadline int64) bool {
	return milestones >= 1 && milestones <= 8 && amount >= int64(milestones) && amount <= MaxAmount &&
		deadline > now && deadline <= now+180*Day
}

func Share(amount int64, count int, milestone int) int64 {
	if count < 1 || milestone < 1 || milestone > count {
		panic("invalid milestone")
	}
	share := amount / int64(count)
	if milestone == count {
		share += amount % int64(count)
	}
	return share
}
