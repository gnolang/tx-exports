package michihack

import (
	"chain/runtime"
	"crypto/sha256"
	"encoding/binary"
	"strconv"
	"time"
)

// draw spreads projects among judges without storing a list per judge.
//
// Judge number j receives, for each of the nine offsets o, the project at
// position (a*(j+o) + b) mod n. Because a has no common factor with n and the
// offsets are all different, every judge gets nine different projects, every
// project appears the same number of times (give or take one) and each time
// next to different rivals.
type draw struct {
	n    int
	a, b int
	offs [projectsPerBallot]int
}

func newDraw(n int, r *rng) draw {
	d := draw{n: n, b: r.below(n)}
	for {
		d.a = 1 + r.below(n)
		if gcd(d.a, n) == 1 {
			break
		}
	}
	for i := 0; i < projectsPerBallot; i++ {
	again:
		o := r.below(n)
		for k := 0; k < i; k++ {
			if d.offs[k] == o {
				goto again
			}
		}
		d.offs[i] = o
	}
	return d
}

// positions returns the nine positions assigned to a judge.
func (d draw) positions(seat int) []int {
	out := make([]int, projectsPerBallot)
	for i, o := range d.offs {
		out[i] = (d.a*((seat+o)%d.n) + d.b) % d.n
	}
	return out
}

func gcd(a, b int) int {
	for b != 0 {
		a, b = b, a%b
	}
	return a
}

// rng is splitmix64: tiny, deterministic and good enough to shuffle.
type rng struct{ state uint64 }

// newRng takes its seed from the block time in nanoseconds, which validators
// fix after the transaction is signed. Callers must be direct users: a script
// or another realm could look at the result and revert until it likes it.
// Validators could still influence it, and the README says so.
func newRng(salt string) *rng {
	h := sha256.Sum256([]byte(strconv.FormatInt(time.Now().UnixNano(), 10) + "|" +
		strconv.FormatInt(runtime.ChainHeight(), 10) + "|" + salt))
	return &rng{state: binary.BigEndian.Uint64(h[:8])}
}

func (r *rng) next() uint64 {
	r.state += 0x9e3779b97f4a7c15
	return mix(r.state)
}

func (r *rng) below(n int) int { return int(r.next() % uint64(n)) }

func mix(z uint64) uint64 {
	z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ^ (z >> 27)) * 0x94d049bb133111eb
	return z ^ (z >> 31)
}

// The list of projects still in play is packed two bytes per id, so a
// thousand projects cost two kilobytes of storage.
func packIDs(ids []int) []byte {
	out := make([]byte, 0, len(ids)*2)
	for _, id := range ids {
		out = append(out, byte(id>>8), byte(id))
	}
	return out
}

func aliveCount(b []byte) int       { return len(b) / 2 }
func aliveAt(b []byte, pos int) int { return int(b[pos*2])<<8 | int(b[pos*2+1]) }
