package seedsquare

import (
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/g1gpcv8awnkmwgfgkaf25tswxwwvd75tkmyasfeh/qfmath"
)

// CreateRound initializes a new funding round funded with an initial ugnot matching pool.
func CreateRound(
	cur realm,
	title string,
	desc string,
	mode uint8,
	durationBlocks int64,
	convictionBPS int64,
	pairwiseM int64,
	maxCapBPS int64,
) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}

	title = strings.TrimSpace(title)
	desc = strings.TrimSpace(desc)
	if len(title) == 0 || len(title) > MaxTitleLen {
		panic("invalid round title length")
	}
	if len(desc) > MaxSummaryLen {
		panic("round description too long")
	}
	if durationBlocks < MinDurationBlocks {
		panic("duration must be >= 10 blocks")
	}
	if mode != qfmath.ModeStandardQF && mode != qfmath.ModePairwiseQF {
		panic("invalid allocation mode")
	}
	if mode == qfmath.ModePairwiseQF && pairwiseM <= 0 {
		panic("pairwiseM must be > 0")
	}
	if convictionBPS < 0 || convictionBPS > 10_000 {
		panic("convictionBPS out of range")
	}
	if maxCapBPS < 0 || maxCapBPS > 10_000 {
		panic("maxCapBPS out of range")
	}

	pool := unsafe.OriginSend().AmountOf("ugnot")
	if pool <= 0 {
		panic("matching pool ugnot must be > 0")
	}

	nextRoundID++
	start := runtime.ChainHeight()
	r := &Round{
		ID:                nextRoundID,
		Title:             title,
		Description:       desc,
		Organizer:         cur.Previous().Address(),
		Mode:              mode,
		MatchingPool:      pool,
		StartBlock:        start,
		EndBlock:          start + durationBlocks,
		ConvictionMaxBPS:  convictionBPS,
		PairwiseM:         pairwiseM,
		MaxCapBPS:         maxCapBPS,
		Status:            StatusOpen,
		ContributorTotals: make(map[string]int64),
	}
	saveRound(r)
	return r.ID
}

// TopUpMatchingPool adds ugnot to an open round's matching pool.
func TopUpMatchingPool(cur realm, roundID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	r := mustGetRound(roundID)
	if r.Status != StatusOpen {
		panic("round is not open")
	}
	added := unsafe.OriginSend().AmountOf("ugnot")
	if added <= 0 {
		panic("top-up ugnot must be > 0")
	}
	r.MatchingPool += added
	saveRound(r)
}

// RegisterProject submits a project into an open round for organizer approval.
func RegisterProject(
	cur realm,
	roundID uint64,
	payoutAddr address,
	title string,
	summary string,
	repoURL string,
) uint64 {
	r := mustGetRound(roundID)
	if r.Status != StatusOpen || runtime.ChainHeight() > r.EndBlock {
		panic("round is not accepting projects")
	}
	if len(r.ProjectIDs) >= MaxProjectsPerRound {
		panic("max projects per round reached")
	}

	title = strings.TrimSpace(title)
	summary = strings.TrimSpace(summary)
	repoURL = strings.TrimSpace(repoURL)
	if len(title) == 0 || len(title) > MaxTitleLen {
		panic("invalid project title length")
	}
	if len(summary) == 0 || len(summary) > MaxSummaryLen {
		panic("invalid project summary length")
	}
	if len(repoURL) > MaxURLLen {
		panic("repository URL too long")
	}
	if !payoutAddr.IsValid() {
		panic("invalid payout address")
	}

	nextProjectID++
	p := &Project{
		ID:            nextProjectID,
		RoundID:       roundID,
		Owner:         cur.Previous().Address(),
		PayoutAddress: payoutAddr,
		Title:         title,
		Summary:       summary,
		RepoURL:       repoURL,
		Approved:      false,
	}
	r.ProjectIDs = append(r.ProjectIDs, p.ID)
	saveProject(p)
	saveRound(r)
	return p.ID
}

// ApproveProject toggles whether a registered project is eligible for contributions and matching.
func ApproveProject(cur realm, roundID, projectID uint64, approved bool) {
	r := mustGetRound(roundID)
	if cur.Previous().Address() != r.Organizer {
		panic("only round organizer can approve projects")
	}
	if r.Status != StatusOpen {
		panic("round is already closed")
	}
	p := mustGetProject(projectID)
	if p.RoundID != roundID {
		panic("project does not belong to round")
	}
	p.Approved = approved
	saveProject(p)
}
