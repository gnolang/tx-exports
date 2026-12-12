package oracle

import (
	"chain/runtime"
	"strconv"
)

// Slash punishes a sample that strayed from its peers. Anyone can call it
// and earns ReporterShareBps of the slashed stake, so every attester is
// watched by everyone who would like to be paid for catching them. The rest
// is burned, so reporting yourself never gets the penalty back.
//
// How a sample is judged, so a real market move is never punished:
//   - Peers are the other attesters' samples within FreshBlocks either side
//     of the accused sample, including samples that came after it.
//   - Slashing only opens once that window has fully closed. If the market
//     really moved, the other attesters had the whole window to report the
//     new level too, and the early mover sits inside the band.
//   - The sample is slashable only if it is more than SlashBandBps away
//     from the stake-weighted median of at least max(2, Quorum-1) peers.
//
// Security model, stated plainly: an attacker controlling more stake than
// all honest attesters combined can move the price (and SecurityMargin
// publishes exactly how much that is for every feed). Below that, every
// lie loses SlashBps of the liar's stake.
func Slash(cur realm, symbol string, seq uint64) {
	if !cur.IsCurrent() {
		panic("clarion/oracle: spoofed realm")
	}
	fv := feeds.Get(symbol)
	if fv == nil {
		panic("clarion/oracle: unknown symbol")
	}
	f := fv.(*feedState)
	sv := f.samples.Get(seqKey(seq))
	if sv == nil {
		panic("clarion/oracle: sample not found (or pruned)")
	}
	s := sv.(*sample)
	if s.slashed {
		panic("clarion/oracle: already slashed")
	}
	p := current()
	if runtime.ChainHeight() <= s.Height+p.FreshBlocks {
		panic("clarion/oracle: peers can still report, judging opens after block " +
			strconv.FormatInt(s.Height+p.FreshBlocks, 10))
	}

	ref, peers := peerMedian(f, s, p.FreshBlocks)
	need := p.Quorum - 1
	if need < 2 {
		need = 2
	}
	if peers < need {
		panic("clarion/oracle: not enough peers to judge this sample")
	}
	if withinBps(s.Price, ref, p.SlashBandBps) {
		panic("clarion/oracle: sample is within the band of its peers")
	}

	a := getAttester(s.Attester)
	s.slashed = true
	if a == nil || a.Stake == 0 {
		return // already withdrawn; the sample is still marked and stops counting
	}
	amount := a.Stake / 10000 * p.SlashBps
	if amount == 0 {
		amount = a.Stake
	}
	a.Stake -= amount
	a.Slashed += amount

	// The reporter gets ReporterShareBps of the slash; the rest is burned.
	// In v3 the reporter kept all of it, so a liar could slash their own
	// sample from a second wallet and get the whole penalty back: lying was
	// free. Now self-reporting still burns 90% of the penalty.
	bounty := amount / 10000 * ReporterShareBps
	burned += amount - bounty
	payOut(cur, cur.Previous().Address(), bounty)
}

// ReporterShareBps is the part of a slash paid to whoever reported it.
// The rest is burned: kept in the realm forever and paid to nobody.
const ReporterShareBps int64 = 1000 // 10%

// Burned is the total ugnot ever burned by slashing.
func Burned() int64 { return burned }

// CheckSlashable runs the same judgement as Slash without changing
// anything, for dashboards and the Attack Lab.
func CheckSlashable(symbol string, seq uint64) (slashable bool, reason string, peerPrice int64, peers int) {
	fv := feeds.Get(symbol)
	if fv == nil {
		return false, "unknown symbol", 0, 0
	}
	f := fv.(*feedState)
	sv := f.samples.Get(seqKey(seq))
	if sv == nil {
		return false, "sample not found", 0, 0
	}
	s := sv.(*sample)
	p := current()
	ref, n := peerMedian(f, s, p.FreshBlocks)
	switch {
	case s.slashed:
		return false, "already slashed", ref, n
	case runtime.ChainHeight() <= s.Height+p.FreshBlocks:
		return false, "window still open", ref, n
	case n < 2 || n < p.Quorum-1:
		return false, "not enough peers", ref, n
	case withinBps(s.Price, ref, p.SlashBandBps):
		return false, "within band", ref, n
	}
	return true, "outside band", ref, n
}

// peerMedian is the stake-weighted median of the latest sample per other
// attester within window blocks of s.
func peerMedian(f *feedState, s *sample, window int64) (int64, int) {
	latest := map[string]*sample{}
	f.samples.Iterate("", "", func(_ string, v interface{}) bool {
		o := v.(*sample)
		if o.Attester == s.Attester || o.slashed {
			return false
		}
		d := o.Height - s.Height
		if d < 0 {
			d = -d
		}
		if d > window {
			return false
		}
		if prev, ok := latest[o.Attester]; !ok || o.Seq > prev.Seq {
			latest[o.Attester] = o
		}
		return false
	})
	var pts []point
	for addr, o := range latest {
		pts = append(pts, point{addr: addr, price: o.Price, weight: o.Weight})
	}
	m, ok := weightedMedian(pts)
	if !ok {
		return 0, 0
	}
	return m, len(pts)
}
