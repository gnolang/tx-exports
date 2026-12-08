// Package core is the stateless half of Tesserae.
//
// In Gno, only realms persist state. Packages are pure: given the same
// inputs they must produce the same outputs, forever. That is a feature
// here: the fairness logic is auditable in one file with no chain access.
package core

import "crypto/sha256"

// Entry is one person's participation in a pool.
//
// Commit is published before the pool closes. Reveal is published after.
// The pair proves the entrant could not choose their number once they
// saw everyone else's.
type Entry struct {
	Addr     address
	Commit   [32]byte
	Revealed bool
	Reveal   [32]byte
}

// Pool is one selection round. The realm owns the slice of these.
type Pool struct {
	ID         int
	Title      string
	Owner      address
	ClosesAt   int64 // block height, not wall-clock time
	MaxWinners int
	Entries    []Entry
	Drawn      bool
	Seed       [32]byte
	Winners    []address
}

// Hash32 hashes arbitrary bytes.
func Hash32(b []byte) [32]byte {
	return sha256.Sum256(b)
}

// CommitOf is what an entrant publishes before the close: the hash of
// their secret. It binds them without revealing the secret.
func CommitOf(reveal [32]byte) [32]byte {
	return Hash32(reveal[:])
}

// SeedFrom folds every reveal, in entry order, into one seed.
//
// Order matters on purpose: it is the order of entry, which is public and
// fixed before any reveal happens. Never sort or iterate a map here.
func SeedFrom(reveals [][32]byte) [32]byte {
	buf := make([]byte, 0, len(reveals)*32)
	for _, r := range reveals {
		buf = append(buf, r[:]...)
	}
	return sha256.Sum256(buf)
}

// Rank gives one address a deterministic position for a given seed.
func Rank(seed [32]byte, a address) [32]byte {
	buf := make([]byte, 0, 32+len(a))
	buf = append(buf, seed[:]...)
	buf = append(buf, []byte(a.String())...)
	return sha256.Sum256(buf)
}

// less compares two ranks lexicographically. Written out rather than
// borrowed so the sort is obviously total and deterministic.
func less(a, b [32]byte) bool {
	for i := 0; i < 32; i++ {
		if a[i] < b[i] {
			return true
		}
		if a[i] > b[i] {
			return false
		}
	}
	return false
}

// Select returns the k lowest-ranked addresses, in rank order.
//
// Pure function: no state, no clock, no chain. This is the whole draw.
// Anyone with the seed and the address list reproduces it byte for byte.
func Select(seed [32]byte, addrs []address, k int) []address {
	if k <= 0 || len(addrs) == 0 {
		return []address{}
	}
	if k > len(addrs) {
		k = len(addrs)
	}
	type ranked struct {
		addr address
		rank [32]byte
	}
	rs := make([]ranked, len(addrs))
	for i, a := range addrs {
		rs[i] = ranked{addr: a, rank: Rank(seed, a)}
	}
	// Insertion sort: stable, obvious, and fine for the hundreds of
	// entries a pool will realistically hold.
	for i := 1; i < len(rs); i++ {
		for j := i; j > 0 && less(rs[j].rank, rs[j-1].rank); j-- {
			rs[j], rs[j-1] = rs[j-1], rs[j]
		}
	}
	out := make([]address, k)
	for i := 0; i < k; i++ {
		out[i] = rs[i].addr
	}
	return out
}

// Verify recomputes the draw and compares it to what was published.
// This is the product: a result anyone can check, and no one can edit.
func Verify(seed [32]byte, addrs []address, k int, winners []address) bool {
	got := Select(seed, addrs, k)
	if len(got) != len(winners) {
		return false
	}
	for i := range got {
		if got[i] != winners[i] {
			return false
		}
	}
	return true
}
