// Package lunchvote implements a permissionless community SealedBallot voting
// realm on Gno.land, adding a MsgCall-compatible CreatePollDelimited
// entrypoint alongside CreatePoll while preserving strict direct-user checks.
package lunchvote

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nym-sealedvote001/sealedballot"
)

const (
	// MaxStartDelay caps how far ahead of runtime.ChainHeight() a poll may start.
	MaxStartDelay int64 = 10_000
	// MaxCommitDuration caps commitEndHeight - startHeight in blocks.
	MaxCommitDuration int64 = 50_000
	// MaxRevealDuration caps revealEndHeight - commitEndHeight in blocks.
	MaxRevealDuration int64 = 50_000
	// MaxCombinedDuration caps revealEndHeight - startHeight in blocks.
	// Combined with MaxStartDelay, the total horizon from creation height may reach 110,000 blocks.
	MaxCombinedDuration int64 = 100_000
	// MaxPolls caps total lifetime polls stored by this realm.
	MaxPolls = 1000
	// MaxCommitmentsPerPoll caps commitments stored per poll.
	MaxCommitmentsPerPoll = 500
	// MaxPageSize caps bounded read pagination across polls.
	MaxPageSize = 50
	// MaxDelimitedOptionsLen bounds raw CreatePollDelimited input before splitting.
	MaxDelimitedOptionsLen = 8192

	EventPollCreated   = "PollCreated"
	EventVoteCommitted = "VoteCommitted"
	EventVoteRevealed  = "VoteRevealed"
	EventPollFinalized = "PollFinalized"
)

var (
	ErrUninitialized           = errors.New("lunchvote: realm is not initialized")
	ErrNotLiveRealm            = errors.New("lunchvote: invalid non-live realm")
	ErrNonUserDeployer         = errors.New("lunchvote: must be deployed by a user")
	ErrNonUserCaller           = errors.New("lunchvote: caller must be a direct user call")
	ErrInvalidAddress          = errors.New("lunchvote: invalid address")
	ErrMaxPollsReached         = errors.New("lunchvote: maximum poll limit reached")
	ErrMaxCommitmentsReached   = errors.New("lunchvote: maximum commitments per poll reached")
	ErrStartDelayTooLong       = errors.New("lunchvote: start delay exceeds maximum")
	ErrCommitDurationTooLong   = errors.New("lunchvote: commit duration exceeds maximum")
	ErrRevealDurationTooLong   = errors.New("lunchvote: reveal duration exceeds maximum")
	ErrCombinedDurationTooLong = errors.New("lunchvote: combined poll duration exceeds maximum")
	ErrInvalidDelimiter        = errors.New("lunchvote: invalid options delimiter")
)

var (
	initialized bool
	engine      *sealedballot.Engine
)

func init(cur realm) {
	if !cur.IsCurrent() {
		panic(ErrNotLiveRealm)
	}
	engine = sealedballot.NewEngine(cur.PkgPath())

	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNonUserDeployer)
	}
	deployer := prev.Address()
	if deployer != "" {
		if !deployer.IsValid() {
			panic(ErrInvalidAddress)
		}
		initialized = true
	}
	// When OriginCaller is empty during gno test (*_test.gno) or imported
	// filetest initialization, initialized remains false and all mutating
	// entrypoints fail closed with ErrUninitialized.
}

func assertCaller(cur realm) address {
	if !cur.IsCurrent() {
		panic(ErrNotLiveRealm)
	}
	if !initialized || engine == nil {
		panic(ErrUninitialized)
	}
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic(ErrNonUserCaller)
	}
	caller := prev.Address()
	if !caller.IsValid() {
		panic(ErrInvalidAddress)
	}
	return caller
}

func isAllowedDelimiter(delimiter string) bool {
	switch delimiter {
	case "|", ";", ",", "\n":
		return true
	default:
		return false
	}
}

func parseDelimitedOptions(optionsDelimited, delimiter string) []string {
	if !isAllowedDelimiter(delimiter) {
		panic(ErrInvalidDelimiter)
	}
	if len(optionsDelimited) > MaxDelimitedOptionsLen || strings.TrimSpace(optionsDelimited) == "" {
		panic(sealedballot.ErrInvalidPollConfig)
	}

	rawParts := strings.SplitN(optionsDelimited, delimiter, sealedballot.MaxOptions+2)
	if len(rawParts) < 2 || len(rawParts) > sealedballot.MaxOptions {
		panic(sealedballot.ErrInvalidPollConfig)
	}

	opts := make([]string, len(rawParts))
	seen := make(map[string]struct{}, len(rawParts))
	for i, part := range rawParts {
		opt := strings.TrimSpace(part)
		if opt == "" || len(opt) > sealedballot.MaxOptionLen {
			panic(sealedballot.ErrInvalidPollConfig)
		}
		if _, exists := seen[opt]; exists {
			panic(sealedballot.ErrInvalidPollConfig)
		}
		seen[opt] = struct{}{}
		opts[i] = opt
	}
	return opts
}

// validateHeightBounds verifies chronological window order before computing
// non-negative differences so int64 subtractions cannot overflow, then enforces
// LunchVote's per-phase and combined poll duration limits.
func validateHeightBounds(now, startHeight, commitEndHeight, revealEndHeight int64) {
	if now < 0 {
		panic(sealedballot.ErrInvalidHeight)
	}
	if startHeight < now || commitEndHeight <= startHeight || revealEndHeight <= commitEndHeight {
		panic(sealedballot.ErrInvalidPollConfig)
	}
	if startHeight-now > MaxStartDelay {
		panic(ErrStartDelayTooLong)
	}
	if commitEndHeight-startHeight > MaxCommitDuration {
		panic(ErrCommitDurationTooLong)
	}
	if revealEndHeight-commitEndHeight > MaxRevealDuration {
		panic(ErrRevealDurationTooLong)
	}
	if revealEndHeight-startHeight > MaxCombinedDuration {
		panic(ErrCombinedDurationTooLong)
	}
}

func createPollWithOptions(
	creator address,
	title string,
	description string,
	options []string,
	startHeight int64,
	commitEndHeight int64,
	revealEndHeight int64,
	quorum uint64,
) string {
	now := runtime.ChainHeight()
	validateHeightBounds(now, startHeight, commitEndHeight, revealEndHeight)

	cfg := sealedballot.PollConfig{
		Title:           title,
		Description:     description,
		Options:         options,
		StartHeight:     startHeight,
		CommitEndHeight: commitEndHeight,
		RevealEndHeight: revealEndHeight,
		Quorum:          quorum,
	}
	pollID, err := engine.CreatePoll(creator, now, cfg)
	if err != nil {
		panic(err)
	}
	chain.Emit(
		EventPollCreated,
		"poll_id", pollID,
		"creator", creator.String(),
	)
	return pollID
}

// CreatePoll creates a new permissionless sealed-ballot poll with bounded
// block-height windows derived against runtime.ChainHeight(), up to MaxPolls
// lifetime polls.
func CreatePoll(
	cur realm,
	title string,
	description string,
	options []string,
	startHeight int64,
	commitEndHeight int64,
	revealEndHeight int64,
	quorum uint64,
) string {
	creator := assertCaller(cur)
	if engine.PollCount() >= MaxPolls {
		panic(ErrMaxPollsReached)
	}
	return createPollWithOptions(creator, title, description, options, startHeight, commitEndHeight, revealEndHeight, quorum)
}

// CreatePollDelimited creates a new permissionless sealed-ballot poll using a
// MsgCall-compatible delimited options string and explicit delimiter ("|", ";", ",", or "\n").
func CreatePollDelimited(
	cur realm,
	title string,
	description string,
	optionsDelimited string,
	delimiter string,
	startHeight int64,
	commitEndHeight int64,
	revealEndHeight int64,
	quorum uint64,
) string {
	creator := assertCaller(cur)
	if engine.PollCount() >= MaxPolls {
		panic(ErrMaxPollsReached)
	}
	options := parseDelimitedOptions(optionsDelimited, delimiter)
	return createPollWithOptions(creator, title, description, options, startHeight, commitEndHeight, revealEndHeight, quorum)
}

// CommitVote submits a voter's sealed commitment hash during PhaseCommit,
// up to MaxCommitmentsPerPoll commitments per poll.
// Events emit only poll_id and voter (never commitment hashes or salts).
func CommitVote(cur realm, pollID, commitHash string) {
	voter := assertCaller(cur)
	if summary, ok := engine.GetPoll(pollID); ok && summary.CommitCount >= MaxCommitmentsPerPoll {
		if !engine.HasCommitted(pollID, voter) {
			panic(ErrMaxCommitmentsReached)
		}
	}
	if err := engine.Commit(pollID, voter, runtime.ChainHeight(), commitHash); err != nil {
		panic(err)
	}
	chain.Emit(
		EventVoteCommitted,
		"poll_id", pollID,
		"voter", voter.String(),
	)
}

// RevealVote reveals a voter's committed choice during PhaseReveal.
// Events emit only poll_id, voter, and revealed choice (never salts).
func RevealVote(cur realm, pollID string, choice int, salt string) {
	voter := assertCaller(cur)
	if err := engine.Reveal(pollID, voter, runtime.ChainHeight(), choice, salt); err != nil {
		panic(err)
	}
	chain.Emit(
		EventVoteRevealed,
		"poll_id", pollID,
		"voter", voter.String(),
		"choice", strconv.Itoa(choice),
	)
}

// FinalizePoll locks and returns a poll's tally once currentHeight >= RevealEndHeight.
func FinalizePoll(cur realm, pollID string) sealedballot.PollSummary {
	_ = assertCaller(cur)
	summary, err := engine.Finalize(pollID, runtime.ChainHeight())
	if err != nil {
		panic(err)
	}
	chain.Emit(
		EventPollFinalized,
		"poll_id", pollID,
		"quorum_met", strconv.FormatBool(summary.QuorumMet),
	)
	return summary
}

// Initialized reports whether the realm was initialized by a non-empty user deployer.
func Initialized() bool {
	return initialized
}

// Domain returns the realm domain bound to the underlying voting engine.
func Domain() string {
	return engine.Domain()
}

// PollCount returns the total number of created polls.
func PollCount() int {
	return engine.PollCount()
}

// ListPolls returns a bounded page of poll summaries in ascending creation order.
func ListPolls(offset, count int) []sealedballot.PollSummary {
	if offset < 0 || count <= 0 || engine == nil {
		return nil
	}
	if count > MaxPageSize {
		count = MaxPageSize
	}
	out := make([]sealedballot.PollSummary, 0, count)
	engine.IteratePolls(offset, count, func(s sealedballot.PollSummary) bool {
		out = append(out, s)
		return false
	})
	return out
}

// GetPoll returns a defensive snapshot of pollID if it exists.
func GetPoll(pollID string) (sealedballot.PollSummary, bool) {
	return engine.GetPoll(pollID)
}

// PollPhase returns the lifecycle phase of pollID at runtime.ChainHeight().
func PollPhase(pollID string) (sealedballot.Phase, error) {
	return engine.Phase(pollID, runtime.ChainHeight())
}

// HasCommitted reports whether voter has committed on pollID.
func HasCommitted(pollID string, voter address) bool {
	return engine.HasCommitted(pollID, voter)
}

// HasRevealed reports whether voter has revealed on pollID.
func HasRevealed(pollID string, voter address) bool {
	return engine.HasRevealed(pollID, voter)
}
