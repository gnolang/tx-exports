package jurytest

import (
	"chain/runtime"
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

// SecretHash returns hex(sha256(secret)). A realm that calls
// DrawWithSecret can keep a hash chain: it stores an anchor, accepts a
// secret only if SecretHash(secret) equals it, and then makes that secret
// the new anchor.
func SecretHash(secret string) string {
	sum := sha256.Sum256([]byte(secret))
	return hex.EncodeToString(sum[:])
}

// secretSeed mixes a draw secret into a seed.
func secretSeed(seed []byte, secret string) []byte {
	return hashParts(seed, []byte("secret"), []byte(secret))
}

// candidate is a juror who may be drawn, with weight = counted free stake.
type candidate struct {
	addr   address
	weight uint64
}

// drawSeed is the randomness of one draw. blockTime is the draw block's
// time in Unix nanoseconds (whole seconds on gno.land).
func drawSeed(pool []byte, id uint64, ri int, blockTime int64) []byte {
	return hashParts(pool, []byte("draw"), u64(id), u64(uint64(ri)), u64(uint64(blockTime)))
}

// allowedSet turns the caller's list into a lookup. It is nil (everyone)
// when no list is given. A restricted case always needs a list (checked by
// its callers); for any other case a list is a preference the caller has
// already checked is long enough.
func allowedSet(cs *caseData, allowed *[]address) map[string]bool {
	if allowed == nil {
		return nil
	}
	m := map[string]bool{}
	for _, a := range *allowed {
		m[a.String()] = true
	}
	return m
}

// eligible lists, in address order, the jurors whose counted free stake (see
// weight) covers one seat and who have not sat in an earlier round of cs.
func (c *Court) eligible(cs *caseData) []candidate { return c.eligibleIn(cs, nil) }

// eligibleIn is eligible limited to the allowed set when it is not nil.
func (c *Court) eligibleIn(cs *caseData, allowed map[string]bool) []candidate {
	seated := map[string]bool{}
	for _, a := range cs.excluded {
		seated[a.String()] = true
	}
	for _, r := range cs.rounds {
		for _, s := range r.seats {
			seated[s.juror.String()] = true
		}
	}
	var out []candidate
	now := runtime.ChainHeight()
	c.staked.Iterate("", "", func(key string, v any) bool {
		j := v.(*juror)
		free := weight(j, now)
		if free >= c.cfg.LockAmount && !seated[key] && (allowed == nil || allowed[key]) && (c.barred == nil || !c.barred.Has(key)) {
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

// drawPool returns the entropy pool a draw at height now reads. Without an
// activation delay that is the live pool. With one, time is cut into epochs
// of ActivationBlocks and a draw reads the pool as it was when the previous
// epoch began, so nothing mixed in during the last ActivationBlocks counts.
func (c *Court) drawPool(now int64) []byte {
	d := c.cfg.ActivationBlocks
	if d == 0 {
		return c.pool
	}
	switch now/d - c.poolEpoch {
	case 0:
		return c.poolOlder
	case 1:
		return c.poolStart
	}
	return c.pool
}

// mix folds data into the public entropy pool.
func (c *Court) mix(parts ...[]byte) {
	if d := c.cfg.ActivationBlocks; d > 0 {
		if e := runtime.ChainHeight() / d; e > c.poolEpoch {
			if e == c.poolEpoch+1 {
				c.poolOlder = c.poolStart
			} else {
				c.poolOlder = c.pool
			}
			c.poolStart = c.pool
			c.poolEpoch = e
		}
	}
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
