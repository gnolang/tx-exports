// Package hearthescrow implements HearthEscrow — a trustless multi-milestone
// native ugnot escrow vault, independent dispute arbitration system, and
// soulbound builder guild reputation ledger on Gno.land.
//
// Authored by WebinStudio for the Gnome Tavern Hackathon (Onyx testnet).
package hearthescrow

import (
	"chain"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	RealmPkgPath = "gno.land/r/g17nkgm5lxud7a0cu2yrkl2r03usy59rghqlwmmu/hearthescrow"
	RealmURLPath = "/r/g17nkgm5lxud7a0cu2yrkl2r03usy59rghqlwmmu/hearthescrow"

	DefaultReviewWindowBlocks int64 = 14400  // ~24h at ~6s blocks
	MinReviewWindowBlocks     int64 = 10     // floor to keep timeout claims deterministic
	DefaultDurationBlocks     int64 = 172800 // ~12 days
	MinDurationBlocks         int64 = 20
	MaxApplicantsPerQuest           = 25
	MaxRecentProofs                 = 12
	MaxQuestsPerPage                = 20
)

type QuestStatus uint8

const (
	QuestOpen QuestStatus = iota
	QuestActive
	QuestCompleted
	QuestCancelled
	QuestExpired
)

func (s QuestStatus) String() string {
	switch s {
	case QuestOpen:
		return "Open"
	case QuestActive:
		return "Active"
	case QuestCompleted:
		return "Completed"
	case QuestCancelled:
		return "Cancelled"
	case QuestExpired:
		return "Expired"
	default:
		return "Unknown"
	}
}

type MilestoneStatus uint8

const (
	MilestonePending MilestoneStatus = iota
	MilestoneSubmitted
	MilestonePaid
	MilestoneDisputed
	MilestoneResolved
	MilestoneRefunded
)

func (s MilestoneStatus) String() string {
	switch s {
	case MilestonePending:
		return "Pending"
	case MilestoneSubmitted:
		return "Submitted"
	case MilestonePaid:
		return "Paid"
	case MilestoneDisputed:
		return "Disputed"
	case MilestoneResolved:
		return "Resolved"
	case MilestoneRefunded:
		return "Refunded"
	default:
		return "Unknown"
	}
}

type Milestone struct {
	Index               int
	Title               string
	Bps                 int64
	EscrowUgnot         int64
	Status              MilestoneStatus
	ProofURL            string
	CommitHash          string
	SubmissionNotes     string
	SubmittedHeight     int64
	SettledHeight       int64
	DisputeReason       string
	DisputeBy           address
	ArbiterRuling       string
	BuilderPaidUgnot    int64
	PatronRefundedUgnot int64
	ArbiterPaidUgnot    int64
}

type Application struct {
	Builder       address
	Pitch         string
	RepoURL       string
	AppliedHeight int64
}

type Contribution struct {
	Sponsor     address
	AmountUgnot int64
	Height      int64
}

type Quest struct {
	ID                   uint64
	Key                  string
	Title                string
	Summary              string
	Category             string
	Patron               address
	Builder              address
	Arbiter              address
	ArbiterFeeBps        int64
	ReviewWindowBlocks   int64
	DeadlineHeight       int64
	CreatedHeight        int64
	TotalFundedUgnot     int64
	RemainingEscrowUgnot int64
	Status               QuestStatus
	Milestones           []*Milestone
	Applications         []*Application
	Contributors         []*Contribution
}

type MilestoneReceipt struct {
	QuestID        uint64
	QuestTitle     string
	MilestoneIndex int
	MilestoneTitle string
	Builder        address
	ProofURL       string
	CommitHash     string
	PaidUgnot      int64
	SettledHeight  int64
}

type BuilderProfile struct {
	Address           address
	XP                int64
	MilestonesShipped int
	QuestsCompleted   int
	TotalEarnedUgnot  int64
	DisputesWon       int
	DisputesPartial   int
	DisputesLost      int
	RecentProofs      []MilestoneReceipt
}

type ArbiterProfile struct {
	Address        address
	CasesResolved  int
	TotalFeesUgnot int64
	ActiveDisputes int
}

// Package-level realm state (strictly deterministic AVL trees — zero Go maps).
var (
	realmAddr address

	questSeq   seqid.ID
	quests     *avl.Tree // seqid.ID.String() -> *Quest
	builders   *avl.Tree // address.String()  -> *BuilderProfile
	arbiters   *avl.Tree // address.String()  -> *ArbiterProfile
	proofIndex *avl.Tree // "<questID>:<idx>" -> MilestoneReceipt

	totalEscrowedUgnot    int64
	totalReleasedUgnot    int64
	totalRefundedUgnot    int64
	totalArbiterFeesUgnot int64

	openQuestCount      int
	activeQuestCount    int
	completedQuestCount int
	cancelledQuestCount int
	expiredQuestCount   int
)

func init(cur realm) {
	realmAddr = cur.Address()
	if realmAddr == "" {
		realmAddr = chain.PackageAddress(RealmPkgPath)
	}
	quests = avl.NewTree()
	builders = avl.NewTree()
	arbiters = avl.NewTree()
	proofIndex = avl.NewTree()
	initRouter()
}

func normalizeCategory(raw string) string {
	c := strings.ToLower(strings.TrimSpace(raw))
	if c == "" {
		return "realms"
	}
	switch c {
	case "realms", "defi", "tooling", "frontend", "security", "community", "ai":
		return c
	default:
		panic("hearthescrow: invalid category (allowed: realms, defi, tooling, frontend, security, community, ai)")
	}
}

func questKey(questID uint64) string {
	sid := seqid.ID(questID)
	return sid.String()
}

func getQuestOrPanic(questID uint64) *Quest {
	if questID == 0 {
		panic("hearthescrow: quest not found")
	}
	q, ok := quests.Get(questKey(questID)).(*Quest)
	if !ok || q == nil {
		panic("hearthescrow: quest not found")
	}
	return q
}
