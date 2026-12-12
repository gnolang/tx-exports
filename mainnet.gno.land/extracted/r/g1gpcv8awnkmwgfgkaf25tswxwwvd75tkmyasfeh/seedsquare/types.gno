package seedsquare

import "gno.land/p/g1gpcv8awnkmwgfgkaf25tswxwwvd75tkmyasfeh/qfmath"

const (
	MaxProjectsPerRound     = 25
	MaxContributorsPerRound = 100
	MinContributionUgnot    = int64(100_000) // 0.1 GNOT
	MinDurationBlocks       = int64(10)
	MaxTitleLen             = 80
	MaxSummaryLen           = 240
	MaxURLLen               = 160
)

type RoundStatus uint8

const (
	StatusOpen RoundStatus = iota
	StatusFinalized
	StatusCompleted
	StatusCancelled
)

func (s RoundStatus) String() string {
	switch s {
	case StatusOpen:
		return "Open"
	case StatusFinalized:
		return "Finalized"
	case StatusCompleted:
		return "Completed"
	case StatusCancelled:
		return "Cancelled"
	default:
		return "Unknown"
	}
}

// Round holds configuration, lifecycle status, and escrow accounting for one funding round.
type Round struct {
	ID                 uint64
	Title              string
	Description        string
	Organizer          address
	Mode               uint8
	MatchingPool       int64
	StartBlock         int64
	EndBlock           int64
	ConvictionMaxBPS   int64
	PairwiseM          int64
	MaxCapBPS          int64
	Status             RoundStatus
	ProjectIDs         []uint64
	Contributions      []qfmath.ContributionInput
	ContributorTotals  map[string]int64
	UnclaimedRemainder int64
	RemainderClaimed   bool
}

// Project represents a candidate project registered inside a round.
type Project struct {
	ID            uint64
	RoundID       uint64
	Owner         address
	PayoutAddress address
	Title         string
	Summary       string
	RepoURL       string
	Approved      bool
	DirectTotal   int64
	EffectiveTotal int64
	MatchedAmount int64
	UniqueDonors  int
	Score         uint64
	Claimed       bool
}
