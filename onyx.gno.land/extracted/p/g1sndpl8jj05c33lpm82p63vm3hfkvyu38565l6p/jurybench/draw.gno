package jurybench

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
)

// CommitHash returns the commitment a juror submits for vote with salt:
// hex(sha256(decimal(vote) + ":" + salt + ":" + juror)). Including the
// juror's address stops one juror from copying another's commitment.
// Clients must compute exactly this string; the salt must be 16-128 bytes
// and kept secret until reveal.
func CommitHash(vote int, salt string, juror address) string {
	sum := sha256.Sum256([]byte(strconv.Itoa(vote) + ":" + salt + ":" + juror.String()))
	return hex.EncodeToString(sum[:])
}

// candidate is a juror who may be drawn, with weight = free stake.
type candidate struct {
	addr   address
	weight uint64
}

// drawSeed is the randomness of one draw. blockTime is the draw block's
// time in Unix nanoseconds (whole seconds on gno.land).
func drawSeed(pool []byte, id uint64, ri int, blockTime int64) []byte {
	return hashParts(pool, []byte("draw"), u64(id), u64(uint64(ri)), u64(uint64(blockTime)))
}

// eligible lists, in address order, the jurors whose free stake covers one
// seat and who have not sat in an earlier round of cs.
func (c *Court) eligible(cs *caseData) []candidate {
	seated := map[string]bool{}
	for _, r := range cs.rounds {
		for _, s := range r.seats {
			seated[s.juror.String()] = true
		}
	}
	var out []candidate
	c.staked.Iterate("", "", func(key string, v any) bool {
		j := v.(*juror)
		free := j.stake - j.locked
		if free >= c.cfg.LockAmount && !seated[key] {
			out = append(out, candidate{addr: address(key), weight: uint64(free)})
		}
		return false
	})
	return out
}

// weightedSample picks n distinct candidates, each pick weighted by stake
// among those not yet picked. cands must have at least n entries.
// Cost is O(n * len(cands)), which Config.MaxJurors bounds.
func weightedSample(seed []byte, cands []candidate, n int) []address {
	pool := make([]candidate, len(cands))
	copy(pool, cands)
	out := make([]address, 0, n)
	for k := 0; k < n; k++ {
		var total uint64
		for _, cd := range pool {
			total += cd.weight
		}
		x := uniform(seed, uint64(k), total)
		idx := 0
		for i, cd := range pool {
			if x < cd.weight {
				idx = i
				break
			}
			x -= cd.weight
		}
		out = append(out, pool[idx].addr)
		pool = append(pool[:idx], pool[idx+1:]...)
	}
	return out
}

// uniform returns an unbiased number in [0, n) derived from seed and k,
// using rejection sampling over sha256 outputs. n must be > 0.
func uniform(seed []byte, k uint64, n uint64) uint64 {
	max := ^uint64(0)
	limit := max - (max%n+1)%n // largest multiple of n, minus 1
	for ctr := uint64(0); ; ctr++ {
		h := hashParts(seed, u64(k), u64(ctr))
		x := beUint64(h)
		if x <= limit {
			return x % n
		}
	}
}

// mix folds data into the public entropy pool.
func (c *Court) mix(parts ...[]byte) {
	all := make([][]byte, 0, len(parts)+1)
	all = append(all, c.pool)
	all = append(all, parts...)
	c.pool = hashParts(all...)
}

// hashParts is sha256 over length-prefixed parts, so different splits of
// the same bytes never collide.
func hashParts(parts ...[]byte) []byte {
	var buf []byte
	for _, p := range parts {
		buf = append(buf, u64(uint64(len(p)))...)
		buf = append(buf, p...)
	}
	sum := sha256.Sum256(buf)
	return sum[:]
}

func u64(v uint64) []byte {
	b := make([]byte, 8)
	for i := 7; i >= 0; i-- {
		b[i] = byte(v)
		v >>= 8
	}
	return b
}

func beUint64(b []byte) uint64 {
	var v uint64
	for i := 0; i < 8; i++ {
		v = v<<8 | uint64(b[i])
	}
	return v
}

func decodeHash(s string) ([]byte, bool) {
	if len(s) != 64 {
		return nil, false
	}
	b, err := hex.DecodeString(s)
	if err != nil || len(b) != 32 {
		return nil, false
	}
	return b, true
}

func hexString(b []byte) string { return hex.EncodeToString(b) }
