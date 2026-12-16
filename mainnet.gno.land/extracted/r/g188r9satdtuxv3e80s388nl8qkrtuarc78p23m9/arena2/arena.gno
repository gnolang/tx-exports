package arena2

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	minBond = 1000000
	juryBond = 5000000
	window = 3600
	// reportWindow bounds how long an observation stays open after its
	// first report. Finalization (and slashing) therefore always happens
	// while every reporter bond is still locked (see lockUntil).
	reportWindow = 3600
	maxObsAge = 86400
	maxValue = 1000000000000000
)

var (
	tree = avl.NewTree()
	arenaAddr = chain.PackageAddress("gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/arena2")
	providerCount int64
	reportsTotal int64
	finalSeq int64
	assertSeq int64
	slashPool int64
	// Funds already credited to provider bonds, assertion escrow, or the pool.
	reserved int64
)

func num(n int64) string { return strconv.FormatInt(n, 10) }

func deposit() int64 {
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != "ugnot" || coins[0].Amount < minBond {
		panic("arena: expected a ugnot bond of at least 1000000")
	}
	n := coins[0].Amount
	if banker.NewReadonlyBanker().GetCoin(arenaAddr, "ugnot") - reserved < n {
		panic("arena: deposit not funded")
	}
	reserved += n
	return n
}

func pay(cur realm, to address, n int64) {
	if n == 0 {
		return
	}
	reserved -= n
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: n}})
}

func bondKey(a address) string { return "P/" + a.String() }

func BondOf(addr address) int64 {
	v := tree.Get(bondKey(addr))
	if v == nil {
		return 0
	}
	return v.(int64)
}

// lockKey stores a provider's bond lock expiry (Unix seconds). The lock
// only ever moves forward: reporting or voting extends it, topping up or
// re-registering never resets it, and withdrawing never deletes it.
func lockKey(a address) string { return "L/" + a.String() }

// LockUntil returns when addr may withdraw its bond (0 = unlocked).
func LockUntil(addr address) int64 {
	v := tree.Get(lockKey(addr))
	if v == nil {
		return 0
	}
	return v.(int64)
}

func extendLock(a address, until int64) {
	if until > LockUntil(a) {
		tree.Set(lockKey(a), until)
	}
}

func RegisterProvider(cur realm) {
	a := cur.Previous().Address()
	old := BondOf(a)
	n := deposit()
	if old == 0 {
		providerCount++
	}
	tree.Set(bondKey(a), old+n)
}

// WithdrawBond returns the full bond, but only after the provider's lock
// expires. Reporting locks the bond past the observation's finalization
// deadline and voting locks it through the jury window, so a provider
// cannot report an outlier (or vote) and exit before slashing/settlement.
func WithdrawBond(cur realm) int64 {
	a := cur.Previous().Address()
	n := BondOf(a)
	if n == 0 {
		panic("arena: no provider bond")
	}
	if time.Now().Unix() <= LockUntil(a) {
		panic("arena: bond locked until reporting/jury window ends")
	}
	tree.Set(bondKey(a), int64(0))
	providerCount--
	pay(cur, a, n)
	return n
}

type reading struct {
	Provider address
	Value int64
	Digest string
}

type observation struct {
	Series string
	Obs int64
	Rows []reading
	Value int64
	FinalReports int64
	FirstReportAt int64
}

func obsKey(series string, obs int64) string { return "O/" + num(obs) + "/" + series }

func loadObs(series string, obs int64) *observation {
	v := tree.Get(obsKey(series, obs))
	if v == nil {
		return nil
	}
	return v.(*observation)
}

func outlier(v, median int64) bool {
	// Unsigned differences also cover MinInt64 through MaxInt64.
	d := uint64(v) - uint64(median)
	if v < median {
		d = uint64(median) - uint64(v)
	}
	m := uint64(median)
	if median < 0 {
		m = uint64(0) - m
	}
	return d > m/10
}

func validSeries(series string) bool {
	if len(series) == 0 || len(series) > 64 {
		return false
	}
	for i := 0; i < len(series); i++ {
		c := series[i]
		if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {
			return false
		}
	}
	return true
}

func validDigest(digest string) bool {
	if len(digest) != 64 {
		return false
	}
	for i := 0; i < len(digest); i++ {
		c := digest[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// Report posts one bonded provider reading. Validation is syntactic but
// strict: slug-shaped series, observation not in the future and at most
// maxObsAge old, value bounded, digest exactly 64 lowercase hex chars
// (SHA-256 of the source payload). An observation accepts reports only
// within reportWindow of its first report and never after finalization,
// so the median/slash settlement cannot be delayed past bond locks.
func Report(cur realm, series string, obs, value int64, digest string) {
	a := cur.Previous().Address()
	now := time.Now().Unix()
	if BondOf(a) < minBond || !validSeries(series) || obs <= 0 ||
		obs > now || now-obs > maxObsAge ||
		value > maxValue || value < -maxValue || !validDigest(digest) {
		panic("arena: invalid provider or observation")
	}
	key := obsKey(series, obs)
	o := loadObs(series, obs)
	if o != nil && o.FinalReports != 0 {
		panic("arena: observation already finalized")
	}
	if o != nil && now > o.FirstReportAt+reportWindow {
		panic("arena: observation reporting window closed")
	}
	seen := "R/" + a.String() + "/" + key
	if tree.Get(seen) != nil {
		panic("arena: duplicate report")
	}
	tree.Set(seen, true)
	if o == nil {
		o = &observation{Series: series, Obs: obs, FirstReportAt: now}
		tree.Set(key, o)
	}
	o.Rows = append(o.Rows, reading{Provider: a, Value: value, Digest: digest})
	reportsTotal++
	extendLock(a, now+reportWindow)
	if len(o.Rows) < 3 {
		return
	}

	values := make([]int64, len(o.Rows))
	for i, r := range o.Rows {
		values[i] = r.Value
	}
	for end := len(values) - 1; end > 0; end-- {
		for j := 0; j < end; j++ {
			if values[j] > values[j+1] {
				values[j], values[j+1] = values[j+1], values[j]
			}
		}
	}
	o.Value = values[len(values)/2]
	o.FinalReports = int64(len(values))
	finalSeq++
	tree.Set("F/"+num(finalSeq), o)
	// Slash outliers 10% of current bond and pay it to the honest
	// reporters of this same observation (dust to the median reporter),
	// so slashed funds always exit instead of locking in a pool. The
	// median reporter is never an outlier, so honest is never empty
	// when a slash happens.
	var honest []address
	var medianProvider address
	medianFound := false
	for _, r := range o.Rows {
		if r.Value == o.Value && !medianFound {
			medianProvider = r.Provider
			medianFound = true
		}
		if !outlier(r.Value, o.Value) {
			honest = append(honest, r.Provider)
		}
	}
	for _, r := range o.Rows {
		if outlier(r.Value, o.Value) {
			b := BondOf(r.Provider)
			cut := b / 10
			tree.Set(bondKey(r.Provider), b-cut)
			share := cut / int64(len(honest))
			for _, h := range honest {
				pay(cur, h, share)
			}
			pay(cur, medianProvider, cut-share*int64(len(honest)))
		}
	}
}

func GetFinal(series string, obs int64) (value, reports int64, ok bool) {
	o := loadObs(series, obs)
	if o == nil || o.FinalReports == 0 {
		return 0, 0, false
	}
	return o.Value, o.FinalReports, true
}

func ReportCount(series string, obs int64) int64 {
	o := loadObs(series, obs)
	if o == nil {
		return 0
	}
	return int64(len(o.Rows))
}

func SlashPool() int64 { return slashPool }

type ballot struct {
	Juror address
	Support bool
}

type assertion struct {
	Claim string
	Evidence string
	Proposer address
	Challenger address
	Bond int64
	WindowEnd int64
	Status string
	ProposerWon bool
	Votes []ballot
}

func lookup(id int64) *assertion {
	v := tree.Get("A/"+num(id))
	if v == nil {
		return nil
	}
	return v.(*assertion)
}

func Assert(cur realm, claim, evidence string) int64 {
	if len(claim) == 0 || len(claim) > 512 || len(evidence) == 0 || len(evidence) > 2048 {
		panic("arena: claim/evidence length out of bounds")
	}
	b := deposit()
	assertSeq++
	tree.Set("A/"+num(assertSeq), &assertion{
		Claim: claim, Evidence: evidence, Proposer: cur.Previous().Address(),
		Bond: b, WindowEnd: time.Now().Unix()+window, Status: "pending",
	})
	return assertSeq
}

func Challenge(cur realm, id int64) {
	s := lookup(id)
	a := cur.Previous().Address()
	if s == nil || s.Status != "pending" || a == s.Proposer || time.Now().Unix() >= s.WindowEnd {
		panic("arena: cannot challenge")
	}
	if deposit() != s.Bond {
		panic("arena: challenge bond must match")
	}
	s.Challenger = a
	s.Status = "challenged"
}

func Vote(cur realm, id int64, supportProposer bool) {
	s := lookup(id)
	a := cur.Previous().Address()
	if s == nil || s.Status != "challenged" || time.Now().Unix() >= s.WindowEnd+window || BondOf(a) < juryBond {
		panic("arena: cannot vote")
	}
	if a == s.Proposer || a == s.Challenger {
		panic("arena: proposer/challenger cannot vote on own assertion")
	}
	key := "V/"+num(id)+"/"+a.String()
	if tree.Get(key) != nil {
		panic("arena: duplicate vote")
	}
	tree.Set(key, true)
	s.Votes = append(s.Votes, ballot{Juror: a, Support: supportProposer})
	extendLock(a, s.WindowEnd+window)
}

func Finalize(cur realm, id int64) {
	s := lookup(id)
	if s == nil || s.Status == "finalized" || s.Status == "void" || time.Now().Unix() < s.WindowEnd {
		panic("arena: cannot finalize")
	}
	if s.Status == "pending" {
		s.Status = "finalized"
		s.ProposerWon = true
		pay(cur, s.Proposer, s.Bond)
		return
	}
	if time.Now().Unix() < s.WindowEnd+window {
		panic("arena: jury window open")
	}
	var yes int64
	for _, v := range s.Votes {
		if v.Support {
			yes++
		}
	}
	no := int64(len(s.Votes))-yes
	if yes == no {
		// No-show or tie: void, both bonds refunded in full. The
		// proposer does not win by default.
		s.Status = "void"
		s.ProposerWon = false
		pay(cur, s.Proposer, s.Bond)
		pay(cur, s.Challenger, s.Bond)
		return
	}
	winner, count := s.Proposer, yes
	s.ProposerWon = yes > no
	if !s.ProposerWon {
		winner, count = s.Challenger, no
	}
	s.Status = "finalized"
	fee := s.Bond/10
	share := fee/count
	// Dust from indivisible juror shares goes to the winner so no
	// funds stay locked in slashPool.
	pay(cur, winner, s.Bond+(s.Bond-fee)+(fee-share*count))
	for _, v := range s.Votes {
		if v.Support == s.ProposerWon {
			pay(cur, v.Juror, share)
		}
	}
}

func AssertionResult(id int64) (status string, proposerWon bool, ok bool) {
	s := lookup(id)
	if s == nil {
		return "", false, false
	}
	return s.Status, s.ProposerWon, true
}

func AssertionCount() int64 { return assertSeq }
