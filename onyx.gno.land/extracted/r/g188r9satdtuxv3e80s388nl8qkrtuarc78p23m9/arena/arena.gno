package arena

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
)

var (
	tree = avl.NewTree()
	arenaAddr = chain.PackageAddress("gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/arena")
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

func RegisterProvider(cur realm) {
	a := cur.Previous().Address()
	old := BondOf(a)
	n := deposit()
	if old == 0 {
		providerCount++
	}
	tree.Set(bondKey(a), old+n)
}

func WithdrawBond(cur realm) int64 {
	a := cur.Previous().Address()
	n := BondOf(a)
	if n == 0 {
		panic("arena: no provider bond")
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

func Report(cur realm, series string, obs, value int64, digest string) {
	a := cur.Previous().Address()
	if BondOf(a) < minBond || series == "" || obs <= 0 {
		panic("arena: invalid provider or observation")
	}
	key := obsKey(series, obs)
	seen := "R/" + a.String() + "/" + key
	if tree.Get(seen) != nil {
		panic("arena: duplicate report")
	}
	tree.Set(seen, true)
	o := loadObs(series, obs)
	if o == nil {
		o = &observation{Series: series, Obs: obs}
		tree.Set(key, o)
	}
	o.Rows = append(o.Rows, reading{Provider: a, Value: value, Digest: digest})
	reportsTotal++
	if o.FinalReports != 0 || len(o.Rows) < 3 {
		return
	}

	values := make([]int64, len(o.Rows))
	for i, r := range o.Rows {
		values[i] = r.Value
	}
	for end := len(values)-1; end > 0; end-- {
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
	for _, r := range o.Rows {
		if outlier(r.Value, o.Value) {
			b := BondOf(r.Provider)
			cut := b/10
			tree.Set(bondKey(r.Provider), b-cut)
			slashPool += cut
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
	key := "V/"+num(id)+"/"+a.String()
	if tree.Get(key) != nil {
		panic("arena: duplicate vote")
	}
	tree.Set(key, true)
	s.Votes = append(s.Votes, ballot{Juror: a, Support: supportProposer})
}

func Finalize(cur realm, id int64) {
	s := lookup(id)
	if s == nil || s.Status == "finalized" || time.Now().Unix() < s.WindowEnd {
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
	winner, count := s.Proposer, yes
	s.ProposerWon = yes >= no
	if !s.ProposerWon {
		winner, count = s.Challenger, no
	}
	s.Status = "finalized"
	fee := s.Bond/10
	pay(cur, winner, s.Bond+(s.Bond-fee))
	var share int64
	if count > 0 {
		share = fee/count
	}
	for _, v := range s.Votes {
		if v.Support == s.ProposerWon {
			pay(cur, v.Juror, share)
		}
	}
	slashPool += fee-share*count
}

func AssertionResult(id int64) (status string, proposerWon bool, ok bool) {
	s := lookup(id)
	if s == nil {
		return "", false, false
	}
	return s.Status, s.ProposerWon, true
}

func AssertionCount() int64 { return assertSeq }
