// Package oracle (r/clarion/oracle/v4) is Clarion's staked price oracle.
//
// What changed from v3 (found in a hostile review):
//   - A slash pays the reporter 10% and burns the rest. In v3 the reporter
//     kept everything, so a liar could slash itself from a second wallet.
//   - GetPriceAt checks the oldest sample behind a snapshot, not just the
//     snapshot's age, so settlement never uses data that was stale.
//
// What changed from v2, and why:
//   - Anyone can attest by bonding GNOT. No admin allowlist.
//   - Influence is stake, not head count (stake-weighted median), so
//     splitting into many wallets gains nothing.
//   - A sample that strays from its peers can be slashed by anyone, and
//     the reporter keeps the slashed GNOT. Lying costs real money.
//   - Samples are stamped with the block height by the realm, not by the
//     attester, and only fresh samples count. No price is published until
//     a quorum of fresh attesters agrees.
//   - The feed cannot get stuck: there is no "reject anything far from the
//     current price" rule. When the market moves, the median moves as soon
//     as a majority of stake reports the new level.
//   - Every published price is snapshotted by height, so GetPriceAt can
//     answer "what was the price at block N" for settling markets.
//   - Overflow-safe math throughout, timelocked rule changes.
package oracle

import (
	"chain/runtime"
	"sort"
	"strconv"

	"gno.land/p/nt/avl/v0"
)

const (
	maxAttesters  = 128
	maxStake      = int64(1) << 50
	maxPrice      = int64(1) << 62
	maxHistory    = 512 // samples kept per symbol
	maxSymbolLen  = 32
	PriceDecimals = 8 // prices are fixed-point, 1e8 = 1.0
)

type attester struct {
	Addr        string
	Stake       int64
	UnbondAt    int64 // 0 while active; otherwise the height Withdraw opens
	Slashed     int64 // total ugnot slashed, ever
	Submissions int
}

type sample struct {
	Seq      uint64
	Attester string
	Price    int64
	Height   int64
	Weight   int64 // the attester's stake when they submitted
	slashed  bool
}

type feedState struct {
	Symbol    string
	nextSeq   uint64
	samples   avl.Tree          // padded seq -> *sample (last maxHistory)
	latest    map[string]uint64 // attester -> seq of their latest sample
	snapshots avl.Tree          // padded height -> price published at that height
}

var (
	attesters avl.Tree // address -> *attester
	active    int      // attesters with a live (not unbonding) stake
	feeds     avl.Tree // symbol -> *feedState
)

// ---- staking ----

// Stake bonds the attached ugnot. Call again to top up.
func Stake(cur realm) {
	if !cur.IsCurrent() {
		panic("clarion/oracle: spoofed realm")
	}
	caller := cur.Previous().Address().String()
	a := getAttester(caller)
	if a != nil && a.UnbondAt != 0 {
		panic("clarion/oracle: unbonding, withdraw first")
	}
	if a == nil && active >= maxAttesters {
		panic("clarion/oracle: attester set is full")
	}
	sent := takeDeposit(cur)
	if sent <= 0 {
		panic("clarion/oracle: attach ugnot to stake")
	}
	if a == nil {
		a = &attester{Addr: caller}
		attesters.Set(caller, a)
		active++
	}
	if a.Stake+sent > maxStake {
		panic("clarion/oracle: stake too large")
	}
	a.Stake += sent
}

// Unbond starts the exit. Your samples stop counting at once, but your
// stake stays slashable for UnbondBlocks, so you cannot lie and run.
func Unbond(cur realm) {
	if !cur.IsCurrent() {
		panic("clarion/oracle: spoofed realm")
	}
	a := mustAttester(cur.Previous().Address().String())
	if a.UnbondAt != 0 {
		panic("clarion/oracle: already unbonding")
	}
	a.UnbondAt = runtime.ChainHeight() + current().UnbondBlocks
	active--
}

// Withdraw returns whatever stake is left once the unbond wait is over.
func Withdraw(cur realm) {
	if !cur.IsCurrent() {
		panic("clarion/oracle: spoofed realm")
	}
	caller := cur.Previous().Address()
	a := mustAttester(caller.String())
	if a.UnbondAt == 0 {
		panic("clarion/oracle: call Unbond first")
	}
	if runtime.ChainHeight() < a.UnbondAt {
		panic("clarion/oracle: still unbonding until block " + strconv.FormatInt(a.UnbondAt, 10))
	}
	amount := a.Stake
	a.Stake = 0
	attesters.Remove(caller.String())
	payOut(cur, caller, amount)
}

// ---- submitting ----

// Submit reports a price for symbol. The realm stamps it with the current
// block height. Nothing is rejected for being far from the current price:
// that rule is what froze v2 during real moves. Bad prices are handled by
// slashing instead.
func Submit(cur realm, symbol string, price int64) {
	if !cur.IsCurrent() {
		panic("clarion/oracle: spoofed realm")
	}
	if len(symbol) == 0 || len(symbol) > maxSymbolLen {
		panic("clarion/oracle: bad symbol")
	}
	if price <= 0 || price > maxPrice {
		panic("clarion/oracle: price out of range")
	}
	caller := cur.Previous().Address().String()
	a := mustAttester(caller)
	if a.UnbondAt != 0 {
		panic("clarion/oracle: unbonding attesters cannot submit")
	}
	if a.Stake < current().MinStake {
		panic("clarion/oracle: stake below minimum, top up first")
	}

	f := feedFor(symbol)
	h := runtime.ChainHeight()
	s := &sample{Seq: f.nextSeq, Attester: caller, Price: price, Height: h, Weight: a.Stake}
	f.samples.Set(seqKey(s.Seq), s)
	f.latest[caller] = s.Seq
	f.nextSeq++
	a.Submissions++
	prune(f)

	if p, _, oldest, ok := aggregateWithAge(f, h); ok {
		f.snapshots.Set(hKey(h), snapshot{Price: p, Oldest: oldest})
	}
}

// prune keeps the last maxHistory samples. Samples older than that are far
// outside any freshness or slashing window.
func prune(f *feedState) {
	if f.nextSeq <= maxHistory {
		return
	}
	old := f.nextSeq - maxHistory - 1
	if v, ok := f.samples.Remove(seqKey(old)); ok {
		s := v.(*sample)
		if f.latest[s.Attester] == old {
			delete(f.latest, s.Attester)
		}
	}
}

// counted returns the samples that make up the price at height h: each
// active attester's latest sample, if fresh at h and never slashed.
func counted(f *feedState, h int64) []point {
	p := current()
	var pts []point
	for addr, seq := range f.latest {
		v := f.samples.Get(seqKey(seq))
		if v == nil {
			continue
		}
		s := v.(*sample)
		if s.slashed || s.Height > h || h-s.Height > p.FreshBlocks {
			continue
		}
		a := getAttester(addr)
		if a == nil || a.UnbondAt != 0 {
			continue
		}
		w := s.Weight
		if a.Stake < w {
			w = a.Stake // slashed since: the weight follows the stake at risk
		}
		if w <= 0 {
			continue
		}
		pts = append(pts, point{addr: addr, price: s.Price, weight: w, height: s.Height})
	}
	return pts
}

func aggregate(f *feedState, h int64) (price int64, count int, ok bool) {
	price, count, _, ok = aggregateWithAge(f, h)
	return price, count, ok
}

// aggregateWithAge also returns the height of the oldest sample behind the
// price, so a snapshot knows when it stops being backed by fresh data.
func aggregateWithAge(f *feedState, h int64) (price int64, count int, oldest int64, ok bool) {
	pts := counted(f, h)
	if len(pts) < current().Quorum {
		return 0, len(pts), 0, false
	}
	oldest = h
	for _, p := range pts {
		if p.height < oldest {
			oldest = p.height
		}
	}
	m, ok := weightedMedian(pts)
	return m, len(pts), oldest, ok
}

// snapshot is a published price and the height of the oldest sample it was
// built from.
type snapshot struct {
	Price  int64
	Oldest int64
}

// ---- reads (free, not crossing) ----

// GetPrice returns the stake-weighted median of fresh samples right now.
// ok is false when fewer than Quorum fresh attesters exist: consumers get
// no number rather than a weak one.
func GetPrice(symbol string) (price int64, attestersCounted int, ok bool) {
	v := feeds.Get(symbol)
	if v == nil {
		return 0, 0, false
	}
	return aggregate(v.(*feedState), runtime.ChainHeight())
}

// GetPriceAt returns the price published at or most recently before
// height, provided every sample behind it was still fresh at height. This
// is what a market settles on: the price at its close, not whenever
// someone asks.
//
// v3 only checked the snapshot's own age, so a snapshot built from samples
// that were already old could be returned for a height where those samples
// had gone stale (up to twice the freshness window). v4 checks the oldest
// sample instead, so GetPriceAt never answers where GetPrice would have
// said "no fresh quorum".
func GetPriceAt(symbol string, height int64) (price int64, publishedAt int64, ok bool) {
	v := feeds.Get(symbol)
	if v == nil || height < 0 {
		return 0, 0, false
	}
	f := v.(*feedState)
	var snap snapshot
	// ReverseIterate includes its end key, so this is "at or before height".
	f.snapshots.ReverseIterate("", hKey(height), func(k string, val interface{}) bool {
		at, _ := strconv.ParseInt(k, 10, 64)
		snap, publishedAt, ok = val.(snapshot), at, true
		return true
	})
	if !ok || height-snap.Oldest > current().FreshBlocks {
		return 0, 0, false
	}
	return snap.Price, publishedAt, true
}

// SecurityMargin says what it would take to move symbol's price: you need
// at least as much stake as all honest fresh attesters combined, and a
// proven bad sample costs SlashBps of it.
func SecurityMargin(symbol string) (stakeToControl int64, lossIfCaught int64) {
	v := feeds.Get(symbol)
	if v == nil {
		return 0, 0
	}
	var total int64
	for _, p := range counted(v.(*feedState), runtime.ChainHeight()) {
		total += p.weight
	}
	return total, total / 10000 * current().SlashBps
}

// GetSubmissions lists the samples behind the current price as
// "addr=price@height#weight", comma separated, sorted by address. The
// Proof Room recomputes the weighted median from exactly this.
func GetSubmissions(symbol string) (record string, ok bool) {
	v := feeds.Get(symbol)
	if v == nil {
		return "", false
	}
	f := v.(*feedState)
	pts := counted(f, runtime.ChainHeight())
	sort.Sort(byAddr(pts))
	for i, p := range pts {
		if i > 0 {
			record += ","
		}
		s := f.samples.Get(seqKey(f.latest[p.addr])).(*sample)
		record += p.addr + "=" + strconv.FormatInt(p.price, 10) + "@" + strconv.FormatInt(s.Height, 10) +
			"#" + strconv.FormatInt(p.weight, 10)
	}
	return record, true
}

// GetSample returns one stored sample, for anyone checking a slash.
func GetSample(symbol string, seq uint64) (attesterAddr string, price int64, height int64, weight int64, slashed bool, ok bool) {
	v := feeds.Get(symbol)
	if v == nil {
		return "", 0, 0, 0, false, false
	}
	sv := v.(*feedState).samples.Get(seqKey(seq))
	if sv == nil {
		return "", 0, 0, 0, false, false
	}
	s := sv.(*sample)
	return s.Attester, s.Price, s.Height, s.Weight, s.slashed, true
}

// GetAttester returns an attester's stake and record.
func GetAttester(addr string) (stake int64, unbondAt int64, slashed int64, submissions int, ok bool) {
	a := getAttester(addr)
	if a == nil {
		return 0, 0, 0, 0, false
	}
	return a.Stake, a.UnbondAt, a.Slashed, a.Submissions, true
}

func ListFeeds() []string {
	var out []string
	feeds.Iterate("", "", func(k string, _ interface{}) bool {
		out = append(out, k)
		return false
	})
	return out
}

// ---- helpers ----

type byAddr []point

func (s byAddr) Len() int           { return len(s) }
func (s byAddr) Less(i, j int) bool { return s[i].addr < s[j].addr }
func (s byAddr) Swap(i, j int)      { s[i], s[j] = s[j], s[i] }

func getAttester(addr string) *attester {
	v := attesters.Get(addr)
	if v == nil {
		return nil
	}
	return v.(*attester)
}

func mustAttester(addr string) *attester {
	a := getAttester(addr)
	if a == nil {
		panic("clarion/oracle: not a staked attester")
	}
	return a
}

func feedFor(symbol string) *feedState {
	if v := feeds.Get(symbol); v != nil {
		return v.(*feedState)
	}
	f := &feedState{Symbol: symbol, latest: map[string]uint64{}}
	feeds.Set(symbol, f)
	return f
}

func seqKey(n uint64) string { return pad(strconv.FormatUint(n, 10)) }
func hKey(h int64) string    { return pad(strconv.FormatInt(h, 10)) }

func pad(s string) string {
	for len(s) < 20 {
		s = "0" + s
	}
	return s
}
