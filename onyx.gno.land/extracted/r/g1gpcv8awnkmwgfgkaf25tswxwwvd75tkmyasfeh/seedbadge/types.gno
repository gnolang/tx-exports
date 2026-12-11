package seedbadge

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

const (
	MinEarlySeedUgnot    int64 = 1_000_000  // 1 GNOT
	MinTavernPatronUgnot int64 = 10_000_000 // 10 GNOT

	TierEarlySeed     = "Early Seed"
	TierTavernPatron  = "Tavern Patron"
	TierFundedBuilder = "Funded Builder"
)

// Badge represents a non-transferable on-chain SVG proof of participation or funding.
type Badge struct {
	ID            uint64
	RoundID       uint64
	ProjectID     uint64
	Owner         address
	Tier          string
	RoundTitle    string
	AmountDisplay string
}

var (
	nextBadgeID uint64
	badgesByID  = avl.NewTree() // id -> *Badge
	claimedKeys = avl.NewTree() // key -> bool
	ownerBadges = avl.NewTree() // owner.String() -> []uint64
)

func resetBadgeStorage() {
	nextBadgeID = 0
	badgesByID = avl.NewTree()
	claimedKeys = avl.NewTree()
	ownerBadges = avl.NewTree()
}

func badgeKey(id uint64) string {
	return strconv.FormatUint(id, 10)
}
