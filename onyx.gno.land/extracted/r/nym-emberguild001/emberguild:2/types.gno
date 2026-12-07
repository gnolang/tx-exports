// Package emberguild implements an on-chain milestone bounty escrow board,
// verified artisan reputation ledger, and tavern toast tipboard on Gno.land.
package emberguild

import (
	"strconv"
	"strings"

	"gno.land/p/nym-emberguild001/guildrules"
)

const (
	StatusOpen      = "OPEN"
	StatusClaimed   = "CLAIMED"
	StatusSubmitted = "SUBMITTED"
	StatusPaid      = "PAID"
	StatusCancelled = "CANCELLED"

	HearthFeeBps int64 = 200 // 2.00% tavern hearth sustainability fee
)

type Quest struct {
	ID             uint64
	Patron         address
	Hunter         address
	Title          string
	Category       string
	Summary        string
	Criteria       string
	RewardUgnot    int64
	Status         string
	Pitch          string
	DeliverableURI string
	ProofSummary   string
	Review         string
	Rating         int
	CreatedHeight  int64
	UpdatedHeight  int64
}

type Adventurer struct {
	Addr            address
	Handle          string
	Specialty       string
	Bio             string
	QuestsPosted    int
	QuestsCompleted int
	EarnedUgnot     int64
	SponsoredUgnot  int64
	TipsReceived    int64
	RatingSum       int
	RatingCount     int
}

type ToastEntry struct {
	ID        uint64
	Sender    address
	Recipient address
	Amount    int64
	Message   string
	Height    int64
}

var (
	quests          []*Quest
	profiles        []*Adventurer
	toasts          []*ToastEntry
	totalEscrowed   int64
	totalSettled    int64
	hearthTreasury  int64
	totalToastTips  int64
)

func getOrCreateProfile(addr address) *Adventurer {
	for _, p := range profiles {
		if p.Addr == addr {
			return p
		}
	}
	short := addr.String()
	if len(short) > 10 {
		short = short[:6] + "..." + short[len(short)-4:]
	}
	p := &Adventurer{
		Addr:      addr,
		Handle:    "wanderer-" + short,
		Specialty: "Builder",
		Bio:       "Gnome Tavern patron & builder",
	}
	profiles = append(profiles, p)
	return p
}

func findQuest(id uint64) *Quest {
	for _, q := range quests {
		if q.ID == id {
			return q
		}
	}
	panic("emberguild: quest #" + strconv.FormatUint(id, 10) + " not found")
}

func avgRatingX10(p *Adventurer) int {
	if p.RatingCount == 0 {
		return 0
	}
	return (p.RatingSum * 10) / p.RatingCount
}

func profileTier(p *Adventurer) string {
	return guildrules.ComputeTier(p.QuestsCompleted, p.EarnedUgnot, avgRatingX10(p))
}

func cleanText(s string, maxLen int) string {
	t := strings.TrimSpace(s)
	if len(t) > maxLen {
		return t[:maxLen]
	}
	return t
}
