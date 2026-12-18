// Package fairpick picks one member of a group at random without trusting
// anyone: not the person who starts the draw, not a validator, not an oracle.
//
// Every player first publishes a commitment, sha256(secret + address).
// After commitments close, players reveal their secrets. The seed is
// sha256 of all revealed secrets, in join order. Nobody can steer the seed
// alone, because nobody knows the other secrets when they commit.
//
// The usual weak spot of commit-reveal is the last revealer, who can see
// the result coming and refuse to reveal. fairpick closes it: a player who
// does not reveal before the deadline is picked automatically. If several
// players stay silent, the seed chooses among them. Refusing to reveal can
// only make your own outcome worse.
package fairpick

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strings"
)

// MinSecretLen keeps secrets long enough that other players cannot guess
// them from the public commitment during the commit phase.
const MinSecretLen = 16

// MaxSecretLen bounds storage and page size.
const MaxSecretLen = 128

// MaxPlayers bounds the work done in one transaction.
const MaxPlayers = 24

var (
	ErrNotCommitPhase = errors.New("fairpick: commitments are closed")
	ErrNotRevealPhase = errors.New("fairpick: not in the reveal phase")
	ErrAlreadyJoined  = errors.New("fairpick: this address already committed")
	ErrNotPlayer      = errors.New("fairpick: this address did not commit")
	ErrAlreadyRevealed = errors.New("fairpick: already revealed")
	ErrBadReveal      = errors.New("fairpick: secret does not match the commitment")
	ErrShortSecret    = errors.New("fairpick: secret must be 16-128 characters of A-Z a-z 0-9 _ -")
	ErrBadCommitment  = errors.New("fairpick: commitment must be 64 hex characters")
	ErrFull           = errors.New("fairpick: table is full")
	ErrTooFew         = errors.New("fairpick: need at least 2 players")
	ErrTooEarly       = errors.New("fairpick: reveal window is still open and not everyone has revealed")
	ErrSettled        = errors.New("fairpick: already settled")
)

// Phase of a draw.
type Phase int

const (
	Committing Phase = iota
	Revealing
	Settled
)

func (p Phase) String() string {
	switch p {
	case Committing:
		return "committing"
	case Revealing:
		return "revealing"
	}
	return "settled"
}

// Player is one seat at the table.
type Player struct {
	Addr       address
	Commitment string // hex sha256(secret + address)
	Secret     string // empty until revealed
	Revealed   bool
}

// Draw is one commit-reveal pick. It holds no coins and knows nothing about
// realms, so any realm can embed it.
type Draw struct {
	Players      []*Player
	Phase        Phase
	RevealEnd    int64 // block height; reveals after this height are refused
	RevealBlocks int64
	Picked       address
	PickedSilent bool // true when the pick fell on a player who never revealed
	Seed         string
}

// New returns a draw that accepts commitments. revealBlocks is how many
// blocks players get to reveal once commitments close.
func New(revealBlocks int64) *Draw {
	if revealBlocks < 1 {
		revealBlocks = 1
	}
	return &Draw{RevealBlocks: revealBlocks}
}

// CommitmentFor returns hex(sha256(secret + addr.String())). Players should
// compute this locally; it is exported for tests and for documentation.
func CommitmentFor(secret string, addr address) string {
	sum := sha256.Sum256([]byte(secret + addr.String()))
	return hex.EncodeToString(sum[:])
}

func (d *Draw) find(addr address) *Player {
	for _, p := range d.Players {
		if p.Addr == addr {
			return p
		}
	}
	return nil
}

// Commit adds a player with their commitment.
func (d *Draw) Commit(addr address, commitment string) error {
	if d.Phase != Committing {
		return ErrNotCommitPhase
	}
	commitment = strings.ToLower(strings.TrimSpace(commitment))
	if len(commitment) != 64 {
		return ErrBadCommitment
	}
	if _, err := hex.DecodeString(commitment); err != nil {
		return ErrBadCommitment
	}
	if d.find(addr) != nil {
		return ErrAlreadyJoined
	}
	if len(d.Players) >= MaxPlayers {
		return ErrFull
	}
	d.Players = append(d.Players, &Player{Addr: addr, Commitment: commitment})
	return nil
}

// Close ends the commit phase at the given height and opens reveals.
func (d *Draw) Close(height int64) error {
	if d.Phase != Committing {
		return ErrNotCommitPhase
	}
	if len(d.Players) < 2 {
		return ErrTooFew
	}
	d.Phase = Revealing
	d.RevealEnd = height + d.RevealBlocks
	return nil
}

// Reveal checks a secret against the player's commitment.
func (d *Draw) Reveal(addr address, secret string, height int64) error {
	if d.Phase != Revealing || height > d.RevealEnd {
		return ErrNotRevealPhase
	}
	p := d.find(addr)
	if p == nil {
		return ErrNotPlayer
	}
	if p.Revealed {
		return ErrAlreadyRevealed
	}
	if !ValidSecret(secret) {
		return ErrShortSecret
	}
	if CommitmentFor(secret, addr) != p.Commitment {
		return ErrBadReveal
	}
	p.Secret = secret
	p.Revealed = true
	return nil
}

// ValidSecret reports whether a secret is 16-128 characters of letters,
// digits, '_' or '-'. Keeping the alphabet small keeps the seed input
// unambiguous ('|' cannot appear) and the pages easy to check by hand.
func ValidSecret(secret string) bool {
	if len(secret) < MinSecretLen || len(secret) > MaxSecretLen {
		return false
	}
	for i := 0; i < len(secret); i++ {
		c := secret[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

// Abandon ends a draw that never got enough players.
func (d *Draw) Abandon() error {
	if d.Phase != Committing {
		return ErrNotCommitPhase
	}
	if len(d.Players) >= 2 {
		return errors.New("fairpick: enough players to close; close it instead")
	}
	d.Phase = Settled
	return nil
}

// AllRevealed reports whether every player has revealed.
func (d *Draw) AllRevealed() bool {
	for _, p := range d.Players {
		if !p.Revealed {
			return false
		}
	}
	return true
}

// Settle picks the player. It works once everyone has revealed, or after the
// reveal window has passed.
func (d *Draw) Settle(height int64) (address, error) {
	if d.Phase == Settled {
		return d.Picked, ErrSettled
	}
	if d.Phase != Revealing {
		return "", ErrNotRevealPhase
	}
	all := d.AllRevealed()
	if !all && height <= d.RevealEnd {
		return "", ErrTooEarly
	}
	seed := SeedOf(d.Players)
	// Candidates: everyone if all revealed, otherwise only the silent ones.
	var pool []*Player
	for _, p := range d.Players {
		if all || !p.Revealed {
			pool = append(pool, p)
		}
	}
	idx := IndexFromSeed(seed, len(pool))
	d.Picked = pool[idx].Addr
	d.PickedSilent = !all
	d.Seed = hex.EncodeToString(seed[:])
	d.Phase = Settled
	return d.Picked, nil
}

// SeedOf hashes the revealed secrets in join order. Unrevealed players add
// their commitment instead, so the seed still depends on every seat.
func SeedOf(players []*Player) [32]byte {
	var b strings.Builder
	for _, p := range players {
		if p.Revealed {
			b.WriteString(p.Secret)
		} else {
			b.WriteString(p.Commitment)
		}
		b.WriteString("|")
	}
	return sha256.Sum256([]byte(b.String()))
}

// IndexFromSeed maps the first 8 bytes of the seed (big-endian) to [0, n).
// With at most 24 players the modulo bias is below 1e-17.
func IndexFromSeed(seed [32]byte, n int) int {
	var v uint64
	for i := 0; i < 8; i++ {
		v = v<<8 | uint64(seed[i])
	}
	return int(v % uint64(n))
}
