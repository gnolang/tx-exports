// Package kimchiboard records the kimchi premium on gno.land: how much more
// a coin costs in Korean won on Upbit and Bithumb than abroad in dollars.
//
// Several reporter keys each fetch the prices on their own and submit one
// report per round. The realm takes the median of every field across the
// reports of a round, computes the premiums from those medians, and marks the
// round confirmed once a quorum of reporters has reported. Other realms read
// the confirmed numbers through the read functions in read.gno.
package kimchiboard

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1prz2qtaxepassstanjpefj6udlwd4tzthealkc/kimchi/v2"
	"gno.land/p/nt/avl/v0"
)

// admin is the key that deployed this realm. It manages the reporter set.
const admin address = "g1prz2qtaxepassstanjpefj6udlwd4tzthealkc"

const (
	// RoundSeconds is the length of a round. A round's id is block time
	// divided by RoundSeconds, so every report lands in the round of the
	// block that includes it.
	RoundSeconds int64 = 600
	// MaxSkewSeconds is how far a report's observation stamp may be from
	// block time. Older or future-dated observations are refused.
	MaxSkewSeconds int64 = 120
	// FlagPPM marks a reported value that is this far from the round
	// median (20_000 ppm = 2%). Flags are shown, the value still counts.
	FlagPPM int64 = 20_000
	// RawRounds is how many of the newest finished rounds (besides the round
	// in progress) keep every raw report for the round page. Older rounds keep
	// medians and premiums only, which cuts the storage deposit a round locks.
	RawRounds = 12
	// MaxKeepRounds caps the history so storage does not grow forever: at
	// most the newest 144 rounds that received a report (24 hours when every
	// 10-minute round gets one). The admin can keep fewer (SetKeepRounds) to
	// lock a smaller storage deposit.
	MaxKeepRounds = 144
)

// Venues are the Korean exchanges whose won prices are reported.
const (
	VenueUpbit   = "upbit"
	VenueBithumb = "bithumb"
)

// nAssets fixes the coin list so per-coin values live in fixed-size arrays,
// stored inline with their round instead of as separate objects.
const nAssets = 4

var assets = [nAssets]string{"BTC", "ETH", "XRP", "SOL"}

// Obs is one asset's prices: won prices on two venues (KRWScale) and the
// price abroad in dollars (USDScale).
type Obs struct {
	Upbit   int64
	Bithumb int64
	USD     int64
}

// Report is one reporter's submission for one round.
type Report struct {
	Reporter   address
	ObservedAt int64        // unix seconds, stamped by the reporter
	IncludedAt int64        // unix seconds, block time
	FX         int64        // USD/KRW reference rate (FXScale)
	USDT       int64        // USDT price on Upbit in won (KRWScale)
	Assets     [nAssets]Obs // aligned with assets
	Payload    string       // the payload as sent, which is what storage keeps
}

// Round is the decoded view of one round (storage is in store.gno): its
// medians and premiums, and its raw reports while the round is among the
// newest RawRounds. History, the chart and the read functions use the medians.
type Round struct {
	ID         int64
	Reports    []Report // nil once the round is older than RawRounds
	NReports   int
	FX         int64
	USDT       int64
	Med        [nAssets]Obs   // median prices
	UpbitPPM   [nAssets]int64 // kimchi premium on Upbit
	BithumbPPM [nAssets]int64 // kimchi premium on Bithumb
	USDTPPM    int64          // USDT on Upbit against the reference rate
	Updated    int64          // block time of the last report
	Confirmed  bool
}

// Reporter is a registered reporting key.
type Reporter struct {
	Addr      address
	Name      string
	Sources   string // where this key fetches abroad prices and the rate
	Reports   int
	LastRound int64
	Active    bool
}

var (
	quorum          = 2
	keepRounds      = MaxKeepRounds
	reporters       avl.Tree // address string -> *Reporter
	rounds          avl.Tree // roundKey(id) -> summary line (store.gno)
	raw             avl.Tree // roundKey(id) -> raw report lines, newest RawRounds only
	current         *Round   // the round in progress, stored as a struct
	order           []int64  // round ids, oldest first
	latestConfirmed int64
)

func roundKey(id int64) string {
	s := strconv.FormatInt(id, 10)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func assetIndex(sym string) int {
	for i, a := range assets {
		if a == sym {
			return i
		}
	}
	return -1
}

func mustAdmin(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if cur.Previous().Address() != admin {
		panic("only the admin can do this")
	}
}

// AddReporter registers a reporting key, or re-activates and renames it.
func AddReporter(cur realm, addr address, name, sources string) {
	mustAdmin(cur)
	if !addr.IsValid() {
		panic("invalid address")
	}
	if len(name) == 0 || len(name) > 32 || len(sources) > 120 {
		panic("name must be 1 to 32 bytes, sources at most 120")
	}
	if v := reporters.Get(addr.String()); v != nil {
		r := v.(*Reporter)
		r.Name, r.Sources, r.Active = name, sources, true
		return
	}
	reporters.Set(addr.String(), &Reporter{Addr: addr, Name: name, Sources: sources, Active: true})
	chain.Emit("ReporterAdded", "addr", addr.String(), "name", name)
}

// RemoveReporter deactivates a reporting key. Its past reports stay.
func RemoveReporter(cur realm, addr address) {
	mustAdmin(cur)
	v := reporters.Get(addr.String())
	if v == nil {
		panic("unknown reporter")
	}
	v.(*Reporter).Active = false
	chain.Emit("ReporterRemoved", "addr", addr.String())
}

// SetQuorum sets how many reports confirm a round.
func SetQuorum(cur realm, n int) {
	mustAdmin(cur)
	if n < 1 || n > 16 {
		panic("quorum must be between 1 and 16")
	}
	quorum = n
}

// SetKeepRounds sets how many rounds the history keeps, between RawRounds
// and MaxKeepRounds. A smaller number takes effect as new rounds start.
func SetKeepRounds(cur realm, n int) {
	mustAdmin(cur)
	if n < RawRounds || n > MaxKeepRounds {
		panic("keep rounds must be between " + strconv.Itoa(RawRounds) + " and " + strconv.Itoa(MaxKeepRounds))
	}
	keepRounds = n
}

// Submit records the caller's report for the current round and returns the
// round id. payload lists every asset, for example:
//
//	t=1765540800;fx=14123456;usdt=145210;BTC=15012300000,15009800000,101234560000;ETH=...;XRP=...;SOL=...
//
// t is the observation time (unix seconds), fx the USD/KRW rate (FXScale),
// usdt the Upbit USDT price (KRWScale), and each asset carries its Upbit
// and Bithumb won prices (KRWScale) and its dollar price abroad (USDScale).
func Submit(cur realm, payload string) int64 {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	if !cur.Previous().IsUserCall() {
		panic("reports must come straight from a reporter key")
	}
	caller := cur.Previous().Address()
	v := reporters.Get(caller.String())
	if v == nil || !v.(*Reporter).Active {
		panic("caller is not an active reporter")
	}
	rep := v.(*Reporter)

	r, err := parsePayload(payload)
	if err != "" {
		panic("bad payload: " + err)
	}
	now := time.Now().Unix()
	if !kimchi.Fresh(r.ObservedAt, now, MaxSkewSeconds) {
		panic("observation is more than " + strconv.FormatInt(MaxSkewSeconds, 10) + "s away from block time")
	}
	r.Reporter = caller
	r.IncludedAt = now
	r.Payload = payload

	id := now / RoundSeconds
	rd := getOrCreateRound(id)
	for _, prev := range rd.Reports {
		if prev.Reporter == caller {
			panic("already reported in round " + strconv.FormatInt(id, 10))
		}
	}
	rd.Reports = append(rd.Reports, r)
	rd.NReports = len(rd.Reports)
	recompute(rd)
	rd.Updated = now
	if rd.Confirmed && id > latestConfirmed {
		latestConfirmed = id
	}
	rep.Reports++
	rep.LastRound = id

	chain.Emit("KimchiReport",
		"round", strconv.FormatInt(id, 10),
		"reporter", caller.String(),
		"reports", strconv.Itoa(rd.NReports),
		"confirmed", strconv.FormatBool(rd.Confirmed),
		"btc_upbit_ppm", strconv.FormatInt(rd.UpbitPPM[0], 10),
	)
	return id
}

func getOrCreateRound(id int64) *Round {
	if current != nil && current.ID == id {
		return current
	}
	if current != nil {
		fold(current)
	}
	current = &Round{ID: id}
	rd := current
	order = append(order, id)
	// the round in progress and the RawRounds finished rounds before it keep
	// their raw reports; the one that just left that window keeps its summary
	if k := len(order) - 2 - RawRounds; k >= 0 {
		raw.Remove(roundKey(order[k]))
	}
	for len(order) > keepRounds {
		rounds.Remove(roundKey(order[0]))
		raw.Remove(roundKey(order[0]))
		order = order[1:]
	}
	return rd
}

// recompute takes the median of every field across the round's reports and
// derives the premiums from the medians.
func recompute(rd *Round) {
	n := len(rd.Reports)
	col := make([]int64, n)
	pick := func(f func(r Report) int64) int64 {
		for i, r := range rd.Reports {
			col[i] = f(r)
		}
		m, _ := kimchi.Median(col)
		return m
	}
	rd.FX = pick(func(r Report) int64 { return r.FX })
	rd.USDT = pick(func(r Report) int64 { return r.USDT })
	for i := range assets {
		o := Obs{
			Upbit:   pick(func(r Report) int64 { return r.Assets[i].Upbit }),
			Bithumb: pick(func(r Report) int64 { return r.Assets[i].Bithumb }),
			USD:     pick(func(r Report) int64 { return r.Assets[i].USD }),
		}
		rd.Med[i] = o
		up, err := kimchi.KimchiPPM(o.Upbit, o.USD, rd.FX)
		if err != nil {
			panic("premium: " + err.Error())
		}
		bt, err := kimchi.KimchiPPM(o.Bithumb, o.USD, rd.FX)
		if err != nil {
			panic("premium: " + err.Error())
		}
		rd.UpbitPPM[i], rd.BithumbPPM[i] = up, bt
	}
	// USDT is quoted in won (KRWScale), the rate in FXScale: scale USDT up
	usdt, err := kimchi.PremiumPPM(rd.USDT*(kimchi.FXScale/kimchi.KRWScale), rd.FX)
	if err != nil {
		panic("usdt premium: " + err.Error())
	}
	rd.USDTPPM = usdt
	// once confirmed a round stays confirmed, also if the admin raises the
	// quorum later, so LatestRound never points at an unconfirmed round
	rd.Confirmed = rd.Confirmed || n >= quorum
}

// parsePayload reads a report. It returns an error string instead of
// panicking so the caller can prefix it.
func parsePayload(p string) (Report, string) {
	var r Report
	if len(p) > 1024 {
		return r, "too long"
	}
	var seen [nAssets]bool
	var haveT, haveFX, haveUSDT bool
	for _, part := range strings.Split(p, ";") {
		kv := strings.SplitN(part, "=", 2)
		if len(kv) != 2 {
			return r, "expected key=value in " + part
		}
		k, val := kv[0], kv[1]
		switch k {
		case "t":
			n, err := strconv.ParseInt(val, 10, 64)
			if err != nil {
				return r, "t"
			}
			r.ObservedAt, haveT = n, true
		case "fx":
			n, ok := positive(val)
			if !ok {
				return r, "fx"
			}
			r.FX, haveFX = n, true
		case "usdt":
			n, ok := positive(val)
			if !ok {
				return r, "usdt"
			}
			r.USDT, haveUSDT = n, true
		default:
			i := assetIndex(k)
			if i < 0 {
				return r, "unknown asset " + k
			}
			if seen[i] {
				return r, "duplicate asset " + k
			}
			f := strings.Split(val, ",")
			if len(f) != 3 {
				return r, k + " needs upbit,bithumb,usd"
			}
			up, ok1 := positive(f[0])
			bt, ok2 := positive(f[1])
			usd, ok3 := positive(f[2])
			if !ok1 || !ok2 || !ok3 {
				return r, k + " prices must be positive integers"
			}
			r.Assets[i] = Obs{Upbit: up, Bithumb: bt, USD: usd}
			seen[i] = true
		}
	}
	if !haveT || !haveFX || !haveUSDT {
		return r, "t, fx and usdt are required"
	}
	for i, ok := range seen {
		if !ok {
			return r, "missing asset " + assets[i]
		}
	}
	return r, ""
}

// positive parses a decimal integer that must be above zero and below 1e15
// (a ceiling far over any real price in these units, so a typo cannot push
// the math toward overflow).
func positive(s string) (int64, bool) {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n <= 0 || n >= 1_000_000_000_000_000 {
		return 0, false
	}
	return n, true
}
