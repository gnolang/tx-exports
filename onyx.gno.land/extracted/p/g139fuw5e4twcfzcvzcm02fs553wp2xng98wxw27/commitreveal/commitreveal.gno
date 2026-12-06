// Package commitreveal provides a small, dependency-free commit-reveal
// protocol for fair on-chain randomness.
//
// How it works
//
//  1. Commit phase: every participant submits a commitment, which is
//     sha256 of (their address, a private random secret). Nobody can see
//     anyone else's secret yet.
//  2. Reveal phase: participants reveal their secrets. Each reveal is checked
//     against the earlier commitment, so nobody can change their mind.
//  3. Finalize: all revealed secrets are hashed together into one seed. Random
//     values are then derived from that seed.
//
// The package is deliberately pure: it never reads the chain. The caller
// (normally a realm) passes in the current block height and the participant
// address as plain values. That keeps it easy to test and independent of
// changes in the std/chain APIs.
//
// Security notes (read these before relying on it)
//
//   - The result is unpredictable as long as at least one participant picks a
//     random secret and reveals it.
//   - Last-revealer bias: someone who commits but refuses to reveal can
//     choose between "outcome with my secret" and "outcome without it". The
//     package exposes Forfeited() so the calling realm can penalise
//     no-shows (for example by keeping a deposit). Setting minReveals higher
//     also limits the damage.
//   - Secrets must be high entropy. A guessable secret such as "1" can be
//     brute-forced from its commitment before the reveal phase.
//   - The commitment includes the participant address, so copying someone
//     else's commitment hash does not let you reveal their secret as yours.
package commitreveal

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
)

// Phase describes which stage a round is in at a given block height.
type Phase int

const (
	PhaseCommit Phase = iota // commits accepted
	PhaseReveal              // reveals accepted
	PhaseClosed              // nothing more accepted, ready to finalize
)

// String returns a readable name for the phase (useful in Render output).
func (p Phase) String() string {
	switch p {
	case PhaseCommit:
		return "commit"
	case PhaseReveal:
		return "reveal"
	case PhaseClosed:
		return "closed"
	}
	return "unknown"
}

var (
	ErrBadConfig        = errors.New("commitreveal: invalid round configuration")
	ErrWrongPhase       = errors.New("commitreveal: action not allowed in this phase")
	ErrEmptyPlayer      = errors.New("commitreveal: player must not be empty")
	ErrBadCommitment    = errors.New("commitreveal: commitment must be 64 lowercase hex characters")
	ErrAlreadyCommitted = errors.New("commitreveal: player already committed")
	ErrNotCommitted     = errors.New("commitreveal: player has not committed")
	ErrAlreadyRevealed  = errors.New("commitreveal: player already revealed")
	ErrEmptySecret      = errors.New("commitreveal: secret must not be empty")
	ErrMismatch         = errors.New("commitreveal: secret does not match commitment")
	ErrAlreadyFinalized = errors.New("commitreveal: round already finalized")
	ErrNotFinalized     = errors.New("commitreveal: round not finalized yet")
	ErrNotEnoughReveals = errors.New("commitreveal: not enough reveals, round aborted")
	ErrBadRange         = errors.New("commitreveal: argument out of range")
	ErrDrawFailed       = errors.New("commitreveal: could not draw an unbiased value")
)

type state int

const (
	stateOpen state = iota
	stateFinalized
	stateAborted
)

const maxDrawAttempts = 128

// Round is a single commit-reveal round. Create one with NewRound.
type Round struct {
	id         string
	commitEnd  int64
	revealEnd  int64
	minReveals int

	commits map[string]string // player -> commitment (hex)
	secrets map[string]string // player -> revealed secret
	order   []string          // players in commit order (deterministic iteration)

	state state
	seed  string
}

// NewRound creates a round.
//
//   - id must be unique per round; it is mixed into the seed so two rounds
//     with identical secrets still produce different randomness.
//   - Commits are accepted while height <= commitEnd.
//   - Reveals are accepted while commitEnd < height <= revealEnd.
//   - minReveals is the number of valid reveals needed for the round to
//     succeed (at least 1).
func NewRound(id string, commitEnd, revealEnd int64, minReveals int) (*Round, error) {
	if id == "" || commitEnd < 0 || revealEnd <= commitEnd || minReveals < 1 {
		return nil, ErrBadConfig
	}
	return &Round{
		id:         id,
		commitEnd:  commitEnd,
		revealEnd:  revealEnd,
		minReveals: minReveals,
		commits:    make(map[string]string),
		secrets:    make(map[string]string),
	}, nil
}

// MakeCommitment computes the commitment a participant should submit during
// the commit phase. Participants can also compute it off-chain.
//
// The player and secret are length-prefixed, so ("ab","c") and ("a","bc")
// can never collide.
func MakeCommitment(player, secret string) string {
	sum := sha256.Sum256([]byte("commitreveal/v1/commit|" + lenPrefixed(player) + lenPrefixed(secret)))
	return hex.EncodeToString(sum[:])
}

// Phase reports the phase of the round at the given block height.
func (r *Round) Phase(height int64) Phase {
	switch {
	case height <= r.commitEnd:
		return PhaseCommit
	case height <= r.revealEnd:
		return PhaseReveal
	default:
		return PhaseClosed
	}
}

// ID returns the round id.
func (r *Round) ID() string { return r.id }

// CommitEnd returns the last height at which commits are accepted.
func (r *Round) CommitEnd() int64 { return r.commitEnd }

// RevealEnd returns the last height at which reveals are accepted.
func (r *Round) RevealEnd() int64 { return r.revealEnd }

// MinReveals returns how many reveals are required for success.
func (r *Round) MinReveals() int { return r.minReveals }

// Commit records a player's commitment. It must be called in the commit phase.
func (r *Round) Commit(player, commitment string, height int64) error {
	if r.state != stateOpen {
		return ErrAlreadyFinalized
	}
	if player == "" {
		return ErrEmptyPlayer
	}
	if r.Phase(height) != PhaseCommit {
		return ErrWrongPhase
	}
	if !validCommitment(commitment) {
		return ErrBadCommitment
	}
	if _, exists := r.commits[player]; exists {
		return ErrAlreadyCommitted
	}
	r.commits[player] = commitment
	r.order = append(r.order, player)
	return nil
}

// Reveal checks a player's secret against their earlier commitment and
// records it. It must be called in the reveal phase.
func (r *Round) Reveal(player, secret string, height int64) error {
	if r.state != stateOpen {
		return ErrAlreadyFinalized
	}
	if r.Phase(height) != PhaseReveal {
		return ErrWrongPhase
	}
	commitment, ok := r.commits[player]
	if !ok {
		return ErrNotCommitted
	}
	if _, done := r.secrets[player]; done {
		return ErrAlreadyRevealed
	}
	if secret == "" {
		return ErrEmptySecret
	}
	if MakeCommitment(player, secret) != commitment {
		return ErrMismatch
	}
	r.secrets[player] = secret
	return nil
}

// Finalize closes the round and computes the seed.
//
// It can be called once the reveal phase is over, or earlier during the
// reveal phase if every committed player has already revealed. If fewer than
// minReveals players revealed, the round is aborted and ErrNotEnoughReveals
// is returned; Forfeited() still works so the caller can handle deposits.
func (r *Round) Finalize(height int64) error {
	if r.state != stateOpen {
		return ErrAlreadyFinalized
	}
	switch r.Phase(height) {
	case PhaseCommit:
		return ErrWrongPhase
	case PhaseReveal:
		if len(r.secrets) != len(r.commits) {
			return ErrWrongPhase
		}
	}
	if len(r.secrets) < r.minReveals {
		r.state = stateAborted
		return ErrNotEnoughReveals
	}
	r.seed = r.computeSeed()
	r.state = stateFinalized
	return nil
}

// IsFinalized reports whether the round finished successfully.
func (r *Round) IsFinalized() bool { return r.state == stateFinalized }

// IsAborted reports whether the round was aborted for too few reveals.
func (r *Round) IsAborted() bool { return r.state == stateAborted }

// Seed returns the final seed as 64 hex characters.
func (r *Round) Seed() (string, error) {
	if err := r.ready(); err != nil {
		return "", err
	}
	return r.seed, nil
}

// CommitCount returns how many players have committed.
func (r *Round) CommitCount() int { return len(r.commits) }

// RevealCount returns how many players have revealed.
func (r *Round) RevealCount() int { return len(r.secrets) }

// HasCommitted reports whether the player has committed.
func (r *Round) HasCommitted(player string) bool {
	_, ok := r.commits[player]
	return ok
}

// HasRevealed reports whether the player has revealed.
func (r *Round) HasRevealed(player string) bool {
	_, ok := r.secrets[player]
	return ok
}

// Commitment returns the stored commitment for a player.
func (r *Round) Commitment(player string) (string, bool) {
	c, ok := r.commits[player]
	return c, ok
}

// Participants returns the players who revealed, in commit order.
func (r *Round) Participants() []string {
	out := make([]string, 0, len(r.secrets))
	for _, p := range r.order {
		if _, ok := r.secrets[p]; ok {
			out = append(out, p)
		}
	}
	return out
}

// Forfeited returns the players who committed but never revealed, in commit
// order. It is only available after Finalize (successful or aborted), so a
// player cannot be flagged while they can still reveal.
func (r *Round) Forfeited() ([]string, error) {
	if r.state == stateOpen {
		return nil, ErrNotFinalized
	}
	out := make([]string, 0)
	for _, p := range r.order {
		if _, ok := r.secrets[p]; !ok {
			out = append(out, p)
		}
	}
	return out, nil
}

// Uint64 returns a deterministic 64-bit value derived from the seed and a
// nonce. Different nonces give independent-looking values.
func (r *Round) Uint64(nonce int) (uint64, error) {
	if err := r.ready(); err != nil {
		return 0, err
	}
	if nonce < 0 {
		return 0, ErrBadRange
	}
	return r.draw(nonce, 0), nil
}

// IntN returns a value in [0, n) derived from the seed and a nonce. It uses
// rejection sampling, so every value in the range is equally likely (no
// modulo bias).
func (r *Round) IntN(nonce, n int) (int, error) {
	if err := r.ready(); err != nil {
		return 0, err
	}
	if nonce < 0 || n <= 0 {
		return 0, ErrBadRange
	}
	un := uint64(n)
	limit := (^uint64(0) / un) * un
	for attempt := 0; attempt < maxDrawAttempts; attempt++ {
		v := r.draw(nonce, attempt)
		if v < limit {
			return int(v % un), nil
		}
	}
	return 0, ErrDrawFailed
}

// PickWinner selects one participant (someone who revealed) uniformly at
// random, using the given nonce.
func (r *Round) PickWinner(nonce int) (string, error) {
	if err := r.ready(); err != nil {
		return "", err
	}
	players := r.Participants()
	idx, err := r.IntN(nonce, len(players))
	if err != nil {
		return "", err
	}
	return players[idx], nil
}

// Shuffle returns a random permutation of 0..n-1 (Fisher-Yates), using
// nonces starting at startNonce. Handy for ordering participants or dealing
// cards.
func (r *Round) Shuffle(startNonce, n int) ([]int, error) {
	if err := r.ready(); err != nil {
		return nil, err
	}
	if startNonce < 0 || n < 0 {
		return nil, ErrBadRange
	}
	perm := make([]int, n)
	for i := range perm {
		perm[i] = i
	}
	for i := n - 1; i > 0; i-- {
		j, err := r.IntN(startNonce+(n-1-i), i+1)
		if err != nil {
			return nil, err
		}
		perm[i], perm[j] = perm[j], perm[i]
	}
	return perm, nil
}

// ---- internal helpers ----

func (r *Round) ready() error {
	switch r.state {
	case stateFinalized:
		return nil
	case stateAborted:
		return ErrNotEnoughReveals
	}
	return ErrNotFinalized
}

func (r *Round) computeSeed() string {
	buf := "commitreveal/v1/seed|" + lenPrefixed(r.id)
	for _, p := range r.order {
		s, ok := r.secrets[p]
		if !ok {
			continue
		}
		buf += lenPrefixed(p) + lenPrefixed(s)
	}
	sum := sha256.Sum256([]byte(buf))
	return hex.EncodeToString(sum[:])
}

func (r *Round) draw(nonce, attempt int) uint64 {
	msg := "commitreveal/v1/draw|" + r.seed + "|" + strconv.Itoa(nonce) + "|" + strconv.Itoa(attempt)
	sum := sha256.Sum256([]byte(msg))
	var v uint64
	for i := 0; i < 8; i++ {
		v = v<<8 | uint64(sum[i])
	}
	return v
}

func lenPrefixed(s string) string {
	return strconv.Itoa(len(s)) + ":" + s + "|"
}

// validCommitment accepts exactly 64 lowercase hex characters.
func validCommitment(c string) bool {
	if len(c) != 64 {
		return false
	}
	raw, err := hex.DecodeString(c)
	if err != nil {
		return false
	}
	return hex.EncodeToString(raw) == c
}
