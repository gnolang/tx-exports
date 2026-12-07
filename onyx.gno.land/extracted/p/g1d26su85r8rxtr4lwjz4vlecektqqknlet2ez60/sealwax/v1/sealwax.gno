package sealwax

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Scheme is the domain separator baked into every commitment preimage.
const Scheme = "sealwax/v1"

// Limits.
const (
	DefaultMaxEntries  = 128
	MaxEntriesLimit    = 1000
	DefaultMaxValueLen = 128
	MaxValueLenLimit   = 4096
	MinSaltLen         = 16
	MaxSaltLen         = 128
	MaxLocalIDLen      = 64
)

var (
	ErrSpoofedRealm     = errors.New("sealwax: realm value is not the current realm")
	ErrNotRealm         = errors.New("sealwax: rounds can only be created by a realm")
	ErrForeignRealm     = errors.New("sealwax: round belongs to another realm")
	ErrInvalidID        = errors.New("sealwax: invalid round id")
	ErrInvalidConfig    = errors.New("sealwax: invalid round config")
	ErrNotCommitPhase   = errors.New("sealwax: commit phase is over")
	ErrNotRevealPhase   = errors.New("sealwax: not in reveal phase")
	ErrNotClosed        = errors.New("sealwax: round is not closed yet")
	ErrInvalidSeal      = errors.New("sealwax: commitment must be 64 hex characters")
	ErrAlreadyCommitted = errors.New("sealwax: address already committed")
	ErrRoundFull        = errors.New("sealwax: round is full")
	ErrNoCommitment     = errors.New("sealwax: no commitment for this address")
	ErrAlreadyRevealed  = errors.New("sealwax: commitment already revealed")
	ErrValueTooLong     = errors.New("sealwax: revealed value is too long")
	ErrInvalidSalt      = errors.New("sealwax: salt must be 16-128 chars of [0-9A-Za-z_-]")
	ErrSealMismatch     = errors.New("sealwax: value and salt do not match the commitment")
	ErrNoReveals        = errors.New("sealwax: nobody revealed")
)

// Phase of a round. Phases only ever move forward.
type Phase int

const (
	PhaseCommit Phase = iota
	PhaseReveal
	PhaseClosed
)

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

// Config describes a round. Heights are absolute block heights.
type Config struct {
	// CommitEnd is the first height at which commitments are refused.
	CommitEnd int64
	// RevealEnd is the first height at which openings are refused.
	RevealEnd int64
	// MaxEntries caps the number of committers (0 = DefaultMaxEntries).
	MaxEntries int
	// MaxValueLen caps the revealed value in bytes (0 = DefaultMaxValueLen).
	MaxValueLen int
	// AllowRecommit lets a committer replace their own sealed commitment
	// while the commit phase is open (e.g. to change a vote). Their place
	// in the commit order is kept.
	AllowRecommit bool
}

// Entry is a read-only copy of one participant's state.
type Entry struct {
	Seq         int     // 1-based commit order
	Who         address // committer (bound into the seal)
	Commitment  string  // lowercase hex sha256
	CommittedAt int64   // height of the (latest) commitment
	Revealed    bool
	Value       string // opened value (only when Revealed)
	Salt        string // opened salt (only when Revealed), for public re-verification
	RevealedAt  int64
}

type entry struct {
	seq         int
	who         address
	commitment  string
	committedAt int64
	revealed    bool
	value       string
	salt        string
	revealedAt  int64
}

func (e *entry) export() Entry {
	return Entry{
		Seq:         e.seq,
		Who:         e.who,
		Commitment:  e.commitment,
		CommittedAt: e.committedAt,
		Revealed:    e.revealed,
		Value:       e.value,
		Salt:        e.salt,
		RevealedAt:  e.revealedAt,
	}
}

// Round is one commit–reveal session. All fields are unexported: realms keep
// the *Round in an unexported variable and expose results through copies.
type Round struct {
	id        string
	homeRealm string // creating realm (sub-realm suffix stripped)
	cfg       Config
	createdAt int64
	byAddr    avl.Tree // address -> *entry
	bySeq     avl.Tree // seqKey(seq) -> *entry
	count     int
	revealed  int
}

// NewRound creates a round owned by the calling realm. rlm must be the
// caller's own `cur`. The round ID is "<realm pkgpath>:<localID>", which is
// globally unique as long as the realm never reuses a localID.
// localID must be 1-64 characters of [a-z0-9._-].
func NewRound(_ int, rlm realm, localID string, cfg Config) (*Round, error) {
	if !rlm.IsCurrent() {
		return nil, ErrSpoofedRealm
	}
	pkgPath := rlm.PkgPath()
	if pkgPath == "" {
		return nil, ErrNotRealm
	}
	if !validLocalID(localID) {
		return nil, ErrInvalidID
	}
	if cfg.MaxEntries == 0 {
		cfg.MaxEntries = DefaultMaxEntries
	}
	if cfg.MaxValueLen == 0 {
		cfg.MaxValueLen = DefaultMaxValueLen
	}
	now := runtime.ChainHeight()
	if cfg.CommitEnd <= now || cfg.RevealEnd <= cfg.CommitEnd ||
		cfg.MaxEntries < 1 || cfg.MaxEntries > MaxEntriesLimit ||
		cfg.MaxValueLen < 1 || cfg.MaxValueLen > MaxValueLenLimit {
		return nil, ErrInvalidConfig
	}
	host, _, _ := chain.SplitPkgSubPath(pkgPath)
	return &Round{
		id:        pkgPath + ":" + localID,
		homeRealm: host,
		cfg:       cfg,
		createdAt: now,
	}, nil
}

// guard checks that rlm is live and belongs to the round's home realm.
func (r *Round) guard(_ int, rlm realm) error {
	if !rlm.IsCurrent() {
		return ErrSpoofedRealm
	}
	host, _, _ := chain.SplitPkgSubPath(rlm.PkgPath())
	if host != r.homeRealm {
		return ErrForeignRealm
	}
	return nil
}

// Commit stores a sealed commitment for rlm.Previous().Address().
func (r *Round) Commit(_ int, rlm realm, commitment string) error {
	if err := r.guard(0, rlm); err != nil {
		return err
	}
	if r.Phase() != PhaseCommit {
		return ErrNotCommitPhase
	}
	seal, ok := normalizeSeal(commitment)
	if !ok {
		return ErrInvalidSeal
	}
	who := rlm.Previous().Address()
	now := runtime.ChainHeight()
	if v := r.byAddr.Get(string(who)); v != nil {
		if !r.cfg.AllowRecommit {
			return ErrAlreadyCommitted
		}
		e := v.(*entry)
		e.commitment = seal
		e.committedAt = now
		return nil
	}
	if r.count >= r.cfg.MaxEntries {
		return ErrRoundFull
	}
	r.count++
	e := &entry{seq: r.count, who: who, commitment: seal, committedAt: now}
	r.byAddr.Set(string(who), e)
	r.bySeq.Set(seqKey(e.seq), e)
	return nil
}

// Reveal opens the commitment of rlm.Previous().Address(). It returns a copy
// of the opened entry. Realms should validate the *meaning* of value (e.g.
// "is this a valid option?") before calling Reveal; a commitment whose value
// is rejected simply stays unopened.
func (r *Round) Reveal(_ int, rlm realm, value, salt string) (Entry, error) {
	if err := r.guard(0, rlm); err != nil {
		return Entry{}, err
	}
	if r.Phase() != PhaseReveal {
		return Entry{}, ErrNotRevealPhase
	}
	who := rlm.Previous().Address()
	v := r.byAddr.Get(string(who))
	if v == nil {
		return Entry{}, ErrNoCommitment
	}
	e := v.(*entry)
	if e.revealed {
		return Entry{}, ErrAlreadyRevealed
	}
	if len(value) > r.cfg.MaxValueLen {
		return Entry{}, ErrValueTooLong
	}
	if !ValidSalt(salt) {
		return Entry{}, ErrInvalidSalt
	}
	if Commitment(r.id, who, value, salt) != e.commitment {
		return Entry{}, ErrSealMismatch
	}
	e.revealed = true
	e.value = value
	e.salt = salt
	e.revealedAt = runtime.ChainHeight()
	r.revealed++
	return e.export(), nil
}

// ID returns the globally unique round ID that is bound into every seal.
func (r *Round) ID() string { return r.id }

// HomeRealm returns the package path of the realm that owns the round.
func (r *Round) HomeRealm() string { return r.homeRealm }

// Config returns a copy of the round configuration (defaults filled in).
func (r *Round) Config() Config { return r.cfg }

// CreatedAt returns the creation height.
func (r *Round) CreatedAt() int64 { return r.createdAt }

// Phase returns the phase at the current block height.
func (r *Round) Phase() Phase {
	return r.PhaseAt(runtime.ChainHeight())
}

// PhaseAt returns the phase the round has (or had) at height h, given the
// current reveal count.
func (r *Round) PhaseAt(h int64) Phase {
	if h < r.cfg.CommitEnd {
		return PhaseCommit
	}
	if h < r.cfg.RevealEnd && r.revealed < r.count {
		return PhaseReveal
	}
	return PhaseClosed
}

// Complete reports whether every commitment has been opened. Realms that
// derive randomness from Seed() should usually require it (and treat an
// incomplete round as void): otherwise whoever controls k seats can, after
// seeing everyone else's openings, pick which of their 2^k - 1 subsets to
// open and so choose among many outcomes. Requiring completeness reduces
// that to a single veto, which is visible and attributable.
func (r *Round) Complete() bool { return r.count > 0 && r.revealed == r.count }

// IsClosed reports whether results are final.
func (r *Round) IsClosed() bool { return r.Phase() == PhaseClosed }

// BlocksLeft returns the number of blocks until the current phase ends
// (0 once closed).
func (r *Round) BlocksLeft() int64 {
	h := runtime.ChainHeight()
	switch r.PhaseAt(h) {
	case PhaseCommit:
		return r.cfg.CommitEnd - h
	case PhaseReveal:
		return r.cfg.RevealEnd - h
	}
	return 0
}

// Size returns the number of committers.
func (r *Round) Size() int { return r.count }

// RevealedCount returns the number of opened commitments.
func (r *Round) RevealedCount() int { return r.revealed }

// Has reports whether who has committed.
func (r *Round) Has(who address) bool { return r.byAddr.Has(string(who)) }

// Entry returns a copy of who's entry.
func (r *Round) Entry(who address) (Entry, bool) {
	v := r.byAddr.Get(string(who))
	if v == nil {
		return Entry{}, false
	}
	return v.(*entry).export(), true
}

// Entries returns copies of all entries in commit order.
func (r *Round) Entries() []Entry {
	out := make([]Entry, 0, r.count)
	r.bySeq.Iterate("", "", func(_ string, v any) bool {
		out = append(out, v.(*entry).export())
		return false
	})
	return out
}

// Opened returns copies of revealed entries in commit order.
func (r *Round) Opened() []Entry {
	out := make([]Entry, 0, r.revealed)
	r.bySeq.Iterate("", "", func(_ string, v any) bool {
		e := v.(*entry)
		if e.revealed {
			out = append(out, e.export())
		}
		return false
	})
	return out
}

// Sealed returns copies of entries that were never opened, in commit order.
// Once the round is closed these commitments are final: they can never be
// revealed.
func (r *Round) Sealed() []Entry {
	out := make([]Entry, 0, r.count-r.revealed)
	r.bySeq.Iterate("", "", func(_ string, v any) bool {
		e := v.(*entry)
		if !e.revealed {
			out = append(out, e.export())
		}
		return false
	})
	return out
}

// Seed returns 32 bytes of shared randomness derived from every opened
// (value, salt) pair, in commit order. Only available once closed.
func (r *Round) Seed() ([]byte, error) {
	if !r.IsClosed() {
		return nil, ErrNotClosed
	}
	if r.revealed == 0 {
		return nil, ErrNoReveals
	}
	var b strings.Builder
	b.WriteString(Scheme)
	b.WriteString("/seed|")
	b.WriteString(r.id)
	b.WriteString("|")
	r.bySeq.Iterate("", "", func(_ string, v any) bool {
		e := v.(*entry)
		if !e.revealed {
			return false
		}
		b.WriteString(string(e.who))
		b.WriteString("|")
		writeLenPrefixed(&b, e.value)
		writeLenPrefixed(&b, e.salt)
		return false
	})
	return sum(b.String()), nil
}

func writeLenPrefixed(b *strings.Builder, s string) {
	b.WriteString(strconv.Itoa(len(s)))
	b.WriteString("|")
	b.WriteString(s)
	b.WriteString("|")
}

// seqKey zero-pads seq so that avl key order equals commit order.
func seqKey(seq int) string {
	s := strconv.Itoa(seq)
	return strings.Repeat("0", 10-len(s)) + s
}

func validLocalID(s string) bool {
	if len(s) == 0 || len(s) > MaxLocalIDLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '_' || c == '-') {
			return false
		}
	}
	return true
}
