// Package oathbook implements Oathbook, an on-chain social accountability
// escrow realm on Gno.land where creators stake GNOT behind public goals,
// check in with verifiable proof on a windowed streak, attract community
// sponsors and cheers, claim 100% upon completion, or face permissionless
// 90/10 beneficiary/keeper slashing upon expiry.
package oathbook

import (
	"strconv"
	"strings"

	"gno.land/p/g19rxtv3j4wwufzvmgs86jmspc38w5eyd22lq0ug/streak"
	"gno.land/p/nt/avl/v0"
)

const (
	RealmPath = "/r/g19rxtv3j4wwufzvmgs86jmspc38w5eyd22lq0ug/oathbook"
	Denom     = "ugnot"

	MinStakeUgnot   int64 = 100_000 // 0.1 GNOT
	MinSponsorUgnot int64 = 10_000  // 0.01 GNOT

	MinTargetCount = 1
	MaxTargetCount = 365
	MinWindowHours = 1
	MaxWindowHours = 720 // 30 days

	MaxTitleLen = 120
	MaxDescLen  = 600
	MaxURLLen   = 300
	MaxNoteLen  = 400
	MaxCheerLen = 280

	BeneficiaryBps int64 = 9000 // 90%
	KeeperBps      int64 = 1000 // 10%
	BpsDenominator int64 = 10000
)

// CheckInEntry records a single verifiable check-in submitted by the Oath creator.
type CheckInEntry struct {
	Index         int
	TimestampUnix int64
	BlockHeight   int64
	ProofURL      string
	Note          string
}

// SponsorEntry records a bonus GNOT pledge added to an active Oath's reward pool.
type SponsorEntry struct {
	Sponsor       address
	AmountUgnot   int64
	Note          string
	TimestampUnix int64
}

// CheerEntry records an on-chain encouragement message posted to an Oath.
type CheerEntry struct {
	Author        address
	Message       string
	TimestampUnix int64
}

// Oath represents a staked public commitment escrowed by the Oathbook realm.
type Oath struct {
	ID                     uint64
	Creator                address
	Beneficiary            address
	Title                  string
	Description            string
	StakeUgnot             int64
	SponsorPoolUgnot       int64
	Tracker                *streak.Tracker
	CheckIns               []*CheckInEntry
	Sponsors               []*SponsorEntry
	Cheers                 []*CheerEntry
	Claimed                bool
	Settled                bool
	SettledAtUnix          int64
	Keeper                 address
	KeeperRewardUgnot      int64
	BeneficiaryPayoutUgnot int64
	CreatedHeight          int64
}

// TotalPoolUgnot returns the combined creator stake plus community sponsor pool.
func (o *Oath) TotalPoolUgnot() int64 {
	return o.StakeUgnot + o.SponsorPoolUgnot
}

// UserProfile aggregates a user's on-chain accountability track record.
type UserProfile struct {
	Address                address
	OathIDs                []uint64
	CreatedCount           int
	CompletedCount         int // Verified finisher badge count (claimed completed oaths)
	ExpiredCount           int
	TotalStakedUgnot       int64
	TotalClaimedUgnot      int64
	TotalSlashedUgnot      int64
	TotalSponsoredUgnot    int64
	TotalKeeperEarnedUgnot int64
	BestStreak             int
}

var (
	oaths      avl.Tree // zero-padded oathID -> *Oath
	users      avl.Tree // addr.String() -> *UserProfile
	nextOathID uint64

	totalOaths              uint64
	activeOaths             uint64
	completedOaths          uint64
	expiredOaths            uint64
	totalEscrowedUgnot      int64
	totalVolumeUgnot        int64
	totalClaimedUgnot       int64
	totalSlashedUgnot       int64
	totalKeeperRewardsUgnot int64
	totalCheckIns           uint64
	totalCheers             uint64
)

// formatOathKey zero-pads uint64 IDs to 20 digits so AVL lexicographical
// ordering matches strict ascending numeric ID order.
func formatOathKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	if len(s) >= 20 {
		return s
	}
	return strings.Repeat("0", 20-len(s)) + s
}

func getOath(id uint64) *Oath {
	if id == 0 {
		return nil
	}
	raw := oaths.Get(formatOathKey(id))
	if raw == nil {
		return nil
	}
	return raw.(*Oath)
}

func mustGetOath(id uint64) *Oath {
	o := getOath(id)
	if o == nil {
		panic("oath not found: " + strconv.FormatUint(id, 10))
	}
	return o
}

func getOrCreateUser(addr address) *UserProfile {
	key := addr.String()
	raw := users.Get(key)
	if raw != nil {
		return raw.(*UserProfile)
	}
	u := &UserProfile{
		Address: addr,
		OathIDs: make([]uint64, 0),
	}
	users.Set(key, u)
	return u
}

func getUser(addrStr string) *UserProfile {
	raw := users.Get(addrStr)
	if raw == nil {
		return nil
	}
	return raw.(*UserProfile)
}
