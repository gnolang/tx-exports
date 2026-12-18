// Package replay is the second Falsis use case: verifiable game replays.
//
// A leaderboard that accepts a high score should know the score is real.
// Re-running a whole replay on-chain costs gas for every tick; Falsis lets a
// player claim "this seed and this input log end with score S", commit to
// every intermediate state, and lets anyone who replays it off-chain prove a
// forged tick by re-running exactly one tick on-chain.
//
// The game is "Orchard": a runner on a 32x32 torus collects fruit. Each tick
// takes one move (U, D, L, R or '.' to stand still). Reaching the fruit adds
// to the score and the next fruit appears where a seeded xorshift64
// generator says. Everything is integer arithmetic, so every machine computes
// the same states.
//
// The commitment reuses p/trace's Merkle tree (same node and padding
// hashes, same paths) with its own leaf domain, so a game state can never be
// passed off as a Life board or the other way round:
//
//	leaf(i) = SHA-256(0x00 || "falsis/replay/v1" || uint64be(i) || state_i)
//
// The input log is public: it is the replay, a few bytes per tick, and the
// realm that uses this package stores it with the claim (cheap). What is
// expensive is running it, and that is what moves off-chain.
package replay

import (
	"crypto/sha256"

	"gno.land/p/g194dl0jcucqzqmzlzvhm9vpwq6lev5kn7hxcvpz/falsis/life"
	"gno.land/p/g194dl0jcucqzqmzlzvhm9vpwq6lev5kn7hxcvpz/falsis/trace"
)

const (
	// Domain separates replay leaves from Life leaves.
	Domain = "falsis/replay/v1"
	// Size is the side of the torus.
	Size = 32
	// StateLen is the canonical encoding length of a State.
	StateLen = 18
	// Combo is the bonus for fruit picked within ComboTicks of the last one.
	Combo      = 2
	ComboTicks = 12
)

// State is everything the game remembers between ticks.
type State struct {
	X, Y   uint8  // runner
	FX, FY uint8  // fruit
	Score  uint32 // points so far
	Since  uint16 // ticks since the last fruit (saturates)
	Rng    uint64 // xorshift64 state, never zero
}

func xorshift(x uint64) uint64 {
	x ^= x << 13
	x ^= x >> 7
	x ^= x << 17
	return x
}

// New starts a game from seed: runner in the centre, first fruit from the rng.
func New(seed uint64) State {
	s := State{X: Size / 2, Y: Size / 2, Rng: seed | 1, Since: 0xffff}
	return spawn(s)
}

func spawn(s State) State {
	for {
		s.Rng = xorshift(s.Rng)
		fx, fy := uint8(s.Rng%Size), uint8((s.Rng>>8)%Size)
		if fx != s.X || fy != s.Y {
			s.FX, s.FY = fx, fy
			return s
		}
	}
}

// ValidMove reports whether m is one of "UDLR.".
func ValidMove(m byte) bool {
	return m == 'U' || m == 'D' || m == 'L' || m == 'R' || m == '.'
}

// Step plays one tick. An invalid move counts as standing still.
func Step(s State, m byte) State {
	switch m {
	case 'U':
		s.Y = (s.Y + Size - 1) % Size
	case 'D':
		s.Y = (s.Y + 1) % Size
	case 'L':
		s.X = (s.X + Size - 1) % Size
	case 'R':
		s.X = (s.X + 1) % Size
	}
	if s.Since < 0xffff {
		s.Since++
	}
	if s.X == s.FX && s.Y == s.FY {
		pts := uint32(1)
		if s.Since <= ComboTicks {
			pts += Combo
		}
		s.Score += pts
		s.Since = 0
		s = spawn(s)
	}
	return s
}

// Run plays the whole input log and returns every state, start included.
func Run(seed uint64, moves string) []State {
	out := make([]State, 0, len(moves)+1)
	s := New(seed)
	out = append(out, s)
	for i := 0; i < len(moves); i++ {
		s = Step(s, moves[i])
		out = append(out, s)
	}
	return out
}

// Bytes is the canonical 18-byte encoding (big-endian fields).
func (s State) Bytes() []byte {
	b := make([]byte, 0, StateLen)
	b = append(b, s.X, s.Y, s.FX, s.FY)
	b = append(b, byte(s.Score>>24), byte(s.Score>>16), byte(s.Score>>8), byte(s.Score))
	b = append(b, byte(s.Since>>8), byte(s.Since))
	return append(b, rngBytes(s.Rng)...)
}

func rngBytes(x uint64) []byte {
	b := make([]byte, 8)
	for i := 7; i >= 0; i-- {
		b[i] = byte(x)
		x >>= 8
	}
	return b
}

// Hex is the hex encoding of Bytes.
func (s State) Hex() string { return life.EncodeHex(s.Bytes()) }

// FromHex decodes a state written by Hex.
func FromHex(h string) (State, error) {
	var s State
	b, err := life.DecodeHex(h)
	if err != nil {
		return s, err
	}
	if len(b) != StateLen {
		return s, life.DecodeErr("replay: state must be 18 bytes")
	}
	s.X, s.Y, s.FX, s.FY = b[0], b[1], b[2], b[3]
	if s.X >= Size || s.Y >= Size || s.FX >= Size || s.FY >= Size {
		return s, life.DecodeErr("replay: position off the board")
	}
	s.Score = uint32(b[4])<<24 | uint32(b[5])<<16 | uint32(b[6])<<8 | uint32(b[7])
	s.Since = uint16(b[8])<<8 | uint16(b[9])
	for _, c := range b[10:] {
		s.Rng = s.Rng<<8 | uint64(c)
	}
	if s.Rng == 0 {
		return s, life.DecodeErr("replay: rng state cannot be zero")
	}
	return s, nil
}

// LeafHash hashes state s as tick i.
func LeafHash(i int, s State) trace.Hash {
	buf := make([]byte, 0, 1+len(Domain)+8+StateLen)
	buf = append(buf, 0x00)
	buf = append(buf, Domain...)
	for k := 7; k >= 0; k-- {
		buf = append(buf, byte(uint64(i)>>(uint(k)*8)))
	}
	buf = append(buf, s.Bytes()...)
	return trace.Hash(sha256.Sum256(buf))
}

// Leaves hashes every state of a run.
func Leaves(states []State) []trace.Hash {
	out := make([]trace.Hash, len(states))
	for i, s := range states {
		out[i] = LeafHash(i, s)
	}
	return out
}

// VerifyFraud checks a one-step fraud proof for tick `tick` of a replay
// committed under root. prev must be the committed state at tick-1 (proved
// by prevPath), move the public input of that tick, and claimed the
// committed leaf at tick (proved by claimedPath). It returns the state the
// verifier computed when fraud is proven, and an error when the proof is
// malformed or the tick was played correctly.
func VerifyFraud(root trace.Hash, ticks, tick int, prev State, prevPath []trace.Hash, move byte, claimed trace.Hash, claimedPath []trace.Hash) (State, error) {
	var none State
	if !trace.ValidGens(ticks) || tick < 1 || tick > ticks {
		return none, life.DecodeErr("replay: tick out of range")
	}
	if !ValidMove(move) {
		return none, life.DecodeErr("replay: invalid move")
	}
	if !trace.VerifyLeaf(root, LeafHash(tick-1, prev), tick-1, ticks, prevPath) {
		return none, life.DecodeErr("replay: previous state is not in the replay")
	}
	if !trace.VerifyLeaf(root, claimed, tick, ticks, claimedPath) {
		return none, life.DecodeErr("replay: claimed leaf is not in the replay")
	}
	got := Step(prev, move)
	if LeafHash(tick, got) == claimed {
		return none, life.DecodeErr("replay: tick was played correctly; no fraud")
	}
	return got, nil
}
