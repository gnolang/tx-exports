// Package sealedballot implements a pure, stateless commit-reveal voting engine
// designed to be instantiated inside Gno.land realm persistent state.
package sealedballot

import (
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

const (
	// MaxOptions bounds the number of selectable options per poll.
	MaxOptions = 32
	// MaxTitleLen caps trimmed poll title byte length.
	MaxTitleLen = 128
	// MaxDescriptionLen caps trimmed poll description byte length.
	MaxDescriptionLen = 2048
	// MaxOptionLen caps trimmed option label byte length.
	MaxOptionLen = 128
)

// Phase represents the deterministic lifecycle stage of a poll.
type Phase uint8

const (
	// PhasePending indicates currentHeight < StartHeight.
	PhasePending Phase = iota
	// PhaseCommit indicates StartHeight <= currentHeight < CommitEndHeight.
	PhaseCommit
	// PhaseReveal indicates CommitEndHeight <= currentHeight < RevealEndHeight.
	PhaseReveal
	// PhaseEnded indicates currentHeight >= RevealEndHeight and not yet finalized.
	PhaseEnded
	// PhaseFinalized indicates Finalize has completed and locked the tally.
	PhaseFinalized
)

// String returns a human-readable phase label.
func (p Phase) String() string {
	switch p {
	case PhasePending:
		return "PENDING"
	case PhaseCommit:
		return "COMMIT"
	case PhaseReveal:
		return "REVEAL"
	case PhaseEnded:
		return "ENDED"
	case PhaseFinalized:
		return "FINALIZED"
	default:
		return "UNKNOWN"
	}
}

// Commitment records a voter's sealed commitment hash submitted during PhaseCommit.
type Commitment struct {
	Voter  address
	Hash   string
	Height int64
}

// Reveal records a voter's verified choice revealed during PhaseReveal.
type Reveal struct {
	Voter  address
	Choice int
	Height int64
}

// PollConfig defines the immutable configuration for creating a poll.
type PollConfig struct {
	Title           string
	Description     string
	Options         []string
	StartHeight     int64
	CommitEndHeight int64
	RevealEndHeight int64
	Quorum          uint64
}

// poll stores the commit-reveal state for a single ballot within an Engine.
type poll struct {
	id              seqid.ID
	domain          string
	creator         address
	config          PollConfig
	commitments     avl.Tree // voter.String() -> *Commitment
	reveals         avl.Tree // voter.String() -> *Reveal
	counts          []uint64
	finalized       bool
	talliedAtHeight int64
}

// PollSummary is a read-only defensive snapshot of a poll's state and tally.
//
// QuorumMet is true if and only if Finalized is true, at least one vote was
// revealed (RevealCount > 0), and uint64(RevealCount) >= Quorum. WinningIndices
// is populated only when QuorumMet is true (and may contain multiple indices
// when options tie for the highest count).
type PollSummary struct {
	ID              string
	Title           string
	Description     string
	Creator         address
	Options         []string
	Counts          []uint64
	StartHeight     int64
	CommitEndHeight int64
	RevealEndHeight int64
	Quorum          uint64
	CommitCount     int
	RevealCount     int
	Finalized       bool
	TalliedAtHeight int64
	QuorumMet       bool
	WinningIndices  []int
}

// Engine manages polls for a single realm domain. Realms store *Engine in
// persistent package-level state; Engine itself holds no package-level globals.
type Engine struct {
	domain string
	nextID seqid.ID
	polls  avl.Tree // seqid.ID.String() -> *poll
}

// NewEngine constructs a new Engine bound to the given realm domain (pkgPath).
// Panics with ErrInvalidDomain if domain is blank, oversized, or has
// leading/trailing whitespace.
func NewEngine(domain string) *Engine {
	if err := validateDomain(domain); err != nil {
		panic(err)
	}
	return &Engine{
		domain: domain,
	}
}

// Domain returns the realm domain bound to this Engine.
func (e *Engine) Domain() string {
	return e.domain
}

// CreatePoll validates cfg against currentHeight, registers a new poll, and returns its ID.
func (e *Engine) CreatePoll(creator address, currentHeight int64, cfg PollConfig) (string, error) {
	if !creator.IsValid() {
		return "", ErrInvalidVoter
	}
	if currentHeight < 0 {
		return "", ErrInvalidHeight
	}
	cleanCfg, err := validateAndCopyConfig(currentHeight, cfg)
	if err != nil {
		return "", err
	}

	id, ok := e.nextID.TryNext()
	if !ok {
		return "", ErrPollIDOverflow
	}
	pollID := id.String()
	p := &poll{
		id:      id,
		domain:  e.domain,
		creator: creator,
		config:  cleanCfg,
		counts:  make([]uint64, len(cleanCfg.Options)),
	}
	e.polls.Set(pollID, p)
	return pollID, nil
}

// Commit stores a voter's commitment hash during [StartHeight, CommitEndHeight).
func (e *Engine) Commit(pollID string, voter address, currentHeight int64, commitHash string) error {
	if currentHeight < 0 {
		return ErrInvalidHeight
	}
	if !voter.IsValid() {
		return ErrInvalidVoter
	}
	if err := ValidateHexHash(commitHash); err != nil {
		return err
	}
	p, ok := e.getPollPtr(pollID)
	if !ok {
		return ErrPollNotFound
	}
	if p.phaseAt(currentHeight) != PhaseCommit {
		return ErrWrongPhase
	}

	key := voter.String()
	if p.commitments.Has(key) {
		return ErrAlreadyCommitted
	}

	p.commitments.Set(key, &Commitment{
		Voter:  voter,
		Hash:   commitHash,
		Height: currentHeight,
	})
	return nil
}

// Reveal verifies and counts a voter's choice and salt during [CommitEndHeight, RevealEndHeight).
// Clients must supply a cryptographically random salt meeting [MinSaltLen, MaxSaltLen].
func (e *Engine) Reveal(pollID string, voter address, currentHeight int64, choice int, salt string) error {
	if currentHeight < 0 {
		return ErrInvalidHeight
	}
	if !voter.IsValid() {
		return ErrInvalidVoter
	}
	if err := validateSalt(salt); err != nil {
		return err
	}
	p, ok := e.getPollPtr(pollID)
	if !ok {
		return ErrPollNotFound
	}
	if p.phaseAt(currentHeight) != PhaseReveal {
		return ErrWrongPhase
	}

	key := voter.String()
	rawCommit := p.commitments.Get(key)
	if rawCommit == nil {
		return ErrNoCommitment
	}
	if p.reveals.Has(key) {
		return ErrAlreadyRevealed
	}
	if choice < 0 || choice >= len(p.config.Options) {
		return ErrInvalidChoice
	}

	commit := rawCommit.(*Commitment)
	expected, err := ComputeCommitment(p.domain, pollID, voter, choice, salt)
	if err != nil {
		return err
	}
	if expected != commit.Hash {
		return ErrCommitmentMismatch
	}

	p.reveals.Set(key, &Reveal{
		Voter:  voter,
		Choice: choice,
		Height: currentHeight,
	})
	p.counts[choice]++
	return nil
}

// Finalize locks the poll's tally once currentHeight >= RevealEndHeight.
// Zero revealed votes never satisfy quorum or produce a winning option.
func (e *Engine) Finalize(pollID string, currentHeight int64) (PollSummary, error) {
	if currentHeight < 0 {
		return PollSummary{}, ErrInvalidHeight
	}
	p, ok := e.getPollPtr(pollID)
	if !ok {
		return PollSummary{}, ErrPollNotFound
	}
	if p.finalized {
		return PollSummary{}, ErrAlreadyFinalized
	}
	if currentHeight < p.config.RevealEndHeight {
		return PollSummary{}, ErrWrongPhase
	}

	p.finalized = true
	p.talliedAtHeight = currentHeight
	return p.summary(), nil
}

// Phase returns the current lifecycle phase of pollID at currentHeight.
func (e *Engine) Phase(pollID string, currentHeight int64) (Phase, error) {
	if currentHeight < 0 {
		return 0, ErrInvalidHeight
	}
	p, ok := e.getPollPtr(pollID)
	if !ok {
		return 0, ErrPollNotFound
	}
	return p.phaseAt(currentHeight), nil
}

// GetPoll returns a defensive snapshot of pollID if it exists.
func (e *Engine) GetPoll(pollID string) (PollSummary, bool) {
	p, ok := e.getPollPtr(pollID)
	if !ok {
		return PollSummary{}, false
	}
	return p.summary(), true
}

// HasCommitted reports whether voter has submitted a commitment for pollID.
func (e *Engine) HasCommitted(pollID string, voter address) bool {
	if !voter.IsValid() {
		return false
	}
	p, ok := e.getPollPtr(pollID)
	if !ok {
		return false
	}
	return p.commitments.Has(voter.String())
}

// HasRevealed reports whether voter has revealed a vote for pollID.
func (e *Engine) HasRevealed(pollID string, voter address) bool {
	if !voter.IsValid() {
		return false
	}
	p, ok := e.getPollPtr(pollID)
	if !ok {
		return false
	}
	return p.reveals.Has(voter.String())
}

// PollCount returns the total number of polls created in this Engine.
func (e *Engine) PollCount() int {
	return e.polls.Size()
}

// IteratePolls walks polls in ascending creation order using offset and count.
// Returning true from fn stops iteration.
func (e *Engine) IteratePolls(offset, count int, fn func(PollSummary) bool) {
	if fn == nil || count <= 0 || offset < 0 {
		return
	}
	e.polls.IterateByOffset(offset, count, func(_ string, val any) bool {
		p := val.(*poll)
		return fn(p.summary())
	})
}

func (e *Engine) getPollPtr(pollID string) (*poll, bool) {
	if pollID == "" || len(pollID) > MaxPollIDLen {
		return nil, false
	}
	raw := e.polls.Get(pollID)
	if raw == nil {
		return nil, false
	}
	return raw.(*poll), true
}

func (p *poll) phaseAt(currentHeight int64) Phase {
	if p.finalized {
		return PhaseFinalized
	}
	if currentHeight < p.config.StartHeight {
		return PhasePending
	}
	if currentHeight < p.config.CommitEndHeight {
		return PhaseCommit
	}
	if currentHeight < p.config.RevealEndHeight {
		return PhaseReveal
	}
	return PhaseEnded
}

func (p *poll) summary() PollSummary {
	opts := make([]string, len(p.config.Options))
	copy(opts, p.config.Options)

	counts := make([]uint64, len(p.counts))
	copy(counts, p.counts)

	revealCount := p.reveals.Size()
	quorumMet := p.finalized && revealCount > 0 && uint64(revealCount) >= p.config.Quorum

	var winners []int
	if quorumMet {
		winners = computeWinners(counts)
	}

	return PollSummary{
		ID:              p.id.String(),
		Title:           p.config.Title,
		Description:     p.config.Description,
		Creator:         p.creator,
		Options:         opts,
		Counts:          counts,
		StartHeight:     p.config.StartHeight,
		CommitEndHeight: p.config.CommitEndHeight,
		RevealEndHeight: p.config.RevealEndHeight,
		Quorum:          p.config.Quorum,
		CommitCount:     p.commitments.Size(),
		RevealCount:     revealCount,
		Finalized:       p.finalized,
		TalliedAtHeight: p.talliedAtHeight,
		QuorumMet:       quorumMet,
		WinningIndices:  winners,
	}
}

func computeWinners(counts []uint64) []int {
	var maxVotes uint64
	var winners []int
	for i, c := range counts {
		if c == 0 {
			continue
		}
		if c > maxVotes {
			maxVotes = c
			winners = []int{i}
		} else if c == maxVotes {
			winners = append(winners, i)
		}
	}
	return winners
}

func validateAndCopyConfig(currentHeight int64, cfg PollConfig) (PollConfig, error) {
	title := strings.TrimSpace(cfg.Title)
	if title == "" || len(title) > MaxTitleLen {
		return PollConfig{}, ErrInvalidPollConfig
	}
	desc := strings.TrimSpace(cfg.Description)
	if len(desc) > MaxDescriptionLen {
		return PollConfig{}, ErrInvalidPollConfig
	}
	if len(cfg.Options) < 2 || len(cfg.Options) > MaxOptions {
		return PollConfig{}, ErrInvalidPollConfig
	}
	if cfg.StartHeight < 0 || cfg.StartHeight < currentHeight || cfg.CommitEndHeight <= cfg.StartHeight || cfg.RevealEndHeight <= cfg.CommitEndHeight {
		return PollConfig{}, ErrInvalidPollConfig
	}

	seen := make(map[string]struct{}, len(cfg.Options))
	opts := make([]string, len(cfg.Options))
	for i, rawOpt := range cfg.Options {
		opt := strings.TrimSpace(rawOpt)
		if opt == "" || len(opt) > MaxOptionLen {
			return PollConfig{}, ErrInvalidPollConfig
		}
		if _, exists := seen[opt]; exists {
			return PollConfig{}, ErrInvalidPollConfig
		}
		seen[opt] = struct{}{}
		opts[i] = opt
	}

	return PollConfig{
		Title:           title,
		Description:     desc,
		Options:         opts,
		StartHeight:     cfg.StartHeight,
		CommitEndHeight: cfg.CommitEndHeight,
		RevealEndHeight: cfg.RevealEndHeight,
		Quorum:          cfg.Quorum,
	}, nil
}
