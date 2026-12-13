package tavern

import (
	"chain/runtime"
	"strings"
	"testing"

	"gno.land/p/g10vml6stzfd36aggmqwaz7w5sy3j998f8kmtdje/fairness"
	"gno.land/p/nt/avl/v0"
)

var (
	alice = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	bob   = address("g1alz3lklv9fl9d5334jnsjzpcv0hetsdkyv3dct")
)

func resetState() {
	players = avl.NewTree()
	bank, reserved = 0, 0
	roundRing = make([]*Round, RoundSlots)
	currentRound, lastRevealed = 0, 0
	numberCounts = make([]int64, Pockets)
	totalSpins, totalStaked, totalPaid = 0, 0, 0
	bjPoolIDs, bjPoolAnchors = make([]uint64, BJMaxPool), make([]string, BJMaxPool)
	bjPoolHead, bjPoolLen = 0, 0
	bjNextChainID, bjNextHandID = 1, 1
	handRing = make([]*Hand, HandSlots)
	bjActiveCount = 0
	bjStats = map[string]int64{}
}

func seedHex(b byte) string {
	s := make([]byte, 32)
	for i := range s {
		s[i] = b
	}
	return fairness.Hex(s)
}

func commitOf(seedHex string) string {
	s, err := fairness.ParseHex32(seedHex)
	if err != nil {
		panic(err)
	}
	c := fairness.Commit(s[:])
	return fairness.Hex(c[:])
}


// panics reports whether fn panics (for non-crossing calls in this realm).
func panics(fn func()) (did bool) {
	defer func() {
		if recover() != nil {
			did = true
		}
	}()
	fn()
	return false
}

func expectNumber(seedHex string, roundID uint64, player address, clientSeed string) int {
	s, _ := fairness.ParseHex32(seedHex)
	return int(fairness.Derive(s[:], roundID, player.String(), clientSeed, Pockets))
}

// setupRound funds the bank and opens round 1 with seed byte 1.
func setupRound(cur realm, t *testing.T) string {
	resetState()
	seed := seedHex(1)
	testing.SetRealm(testing.NewUserRealm(house))
	FundBank(cross(cur), 100000)
	if id := OpenRound(cross(cur), commitOf(seed)); id != 1 {
		t.Fatalf("OpenRound() = %d, want 1", id)
	}
	return seed
}

// --- wagers -----------------------------------------------------------

func TestParseWagers(t *testing.T) {
	ws, stake := ParseWagers("straight:17:100, red:50,dozen:2:25,column:3:1,odd:2")
	if len(ws) != 5 || stake != 178 {
		t.Fatalf("got %d wagers, stake %d", len(ws), stake)
	}
	if wagersString(ws) != "straight:17:100,red:50,dozen:2:25,column:3:1,odd:2" {
		t.Fatalf("round trip: %s", wagersString(ws))
	}
	bad := []string{
		"", "red", "red:0", "red:-5", "red:abc", "blue:10", "straight:37:10", "straight:-1:10", "dozen:00:10", "straight:01x:10",
		"dozen:0:10", "dozen:4:10", "column:2", "straight:5:5:5", "red:501",
		"red:300,black:300", // stake above MaxStake
		"red:1,red:1,red:1,red:1,red:1,red:1,red:1,red:1,red:1,red:1,red:1,red:1,red:1", // too many wagers
	}
	for _, s := range bad {
		if !panics(func() { ParseWagers(s) }) {
			t.Fatalf("ParseWagers(%q) should panic", s)
		}
	}
}

func TestCoverage(t *testing.T) {
	count := func(w Wager) int {
		c := 0
		for n := 0; n < Pockets; n++ {
			if w.covers(n) {
				c++
			}
		}
		return c
	}
	for _, k := range []string{"red", "black", "even", "odd", "low", "high"} {
		if c := count(Wager{Kind: k}); c != 18 {
			t.Fatalf("%s covers %d numbers, want 18", k, c)
		}
	}
	for tgt := 1; tgt <= 3; tgt++ {
		if c := count(Wager{Kind: "dozen", Target: tgt}); c != 12 {
			t.Fatalf("dozen %d covers %d", tgt, c)
		}
		if c := count(Wager{Kind: "column", Target: tgt}); c != 12 {
			t.Fatalf("column %d covers %d", tgt, c)
		}
	}
	for _, k := range []string{"red", "black", "even", "odd", "low", "high"} {
		if (Wager{Kind: k}).covers(0) || (Wager{Kind: k}).covers(DoubleZero) {
			t.Fatalf("%s must lose on 0 and 00", k)
		}
	}
	for tgt := 1; tgt <= 3; tgt++ {
		if (Wager{Kind: "dozen", Target: tgt}).covers(DoubleZero) || (Wager{Kind: "column", Target: tgt}).covers(DoubleZero) {
			t.Fatal("dozens and columns must lose on 00")
		}
	}
	if !(Wager{Kind: "column", Target: 1}).covers(34) || !(Wager{Kind: "dozen", Target: 3}).covers(36) {
		t.Fatal("column/dozen edges wrong")
	}
}

func TestDoubleZero(t *testing.T) {
	ws, stake := ParseWagers("straight:00:10,straight:0:5")
	if stake != 15 || ws[0].Target != DoubleZero || ws[1].Target != 0 {
		t.Fatalf("parse: %+v stake %d", ws, stake)
	}
	if wagersString(ws) != "straight:00:10,straight:0:5" {
		t.Fatalf("round trip: %s", wagersString(ws))
	}
	if p := Payout(ws, DoubleZero); p != 360 {
		t.Fatalf("Payout(00) = %d, want 360", p)
	}
	if p := Payout(ws, 0); p != 180 {
		t.Fatalf("Payout(0) = %d, want 180", p)
	}
	if NumberName(DoubleZero) != "00" || NumberName(0) != "0" {
		t.Fatal("NumberName")
	}
	// House edge: a straight bet returns 36 on 1 of 38 numbers.
	var total int64
	single, _ := ParseWagers("straight:7:1")
	for n := 0; n < Pockets; n++ {
		total += Payout(single, n)
	}
	if total != 36 {
		t.Fatalf("sum of straight payouts over the wheel = %d, want 36 (edge 2/38)", total)
	}
}

func TestSplitsAndCorners(t *testing.T) {
	ws, stake := ParseWagers("split:20-17:10,split:00-3:5,corner:16:10,split:0-00:1")
	if stake != 26 {
		t.Fatalf("stake %d", stake)
	}
	// Canonical form: lower number first, 00 printed as 00.
	if got := wagersString(ws); got != "split:17-20:10,split:3-00:5,corner:16:10,split:0-00:1" {
		t.Fatalf("round trip: %s", got)
	}
	split, _ := ParseWagers("split:17-20:10")
	for _, n := range []int{17, 20} {
		if p := Payout(split, n); p != 180 {
			t.Fatalf("split pays %d on %d, want 180", p, n)
		}
	}
	corner, _ := ParseWagers("corner:16:10")
	for _, n := range []int{16, 17, 19, 20} {
		if p := Payout(corner, n); p != 90 {
			t.Fatalf("corner pays %d on %d, want 90", p, n)
		}
	}
	if Payout(corner, 18) != 0 || Payout(corner, 15) != 0 {
		t.Fatal("corner 16 must not cover 15 or 18")
	}
	// Every inside bet keeps the same edge: total return over the wheel is 36.
	for _, s := range []string{"split:17-20:1", "split:1-2:1", "split:0-00:1", "corner:1:1", "corner:32:1", "street:1:1", "street:34:1", "line:1:1", "line:31:1"} {
		w, _ := ParseWagers(s)
		var total int64
		for n := 0; n < Pockets; n++ {
			total += Payout(w, n)
		}
		if total != 36 {
			t.Fatalf("%s returns %d over the wheel, want 36", s, total)
		}
	}
	bad := []string{
		"split:17-19:1", "split:3-4:1", "split:17-17:1", "split:0-3:1", "split:00-1:1", "split:36-39:1",
		"split:17:1", "split:17-20", "corner:3:1", "corner:33:1", "corner:0:1", "corner:x:1", "corner:16",
		"street:2:1", "street:0:1", "street:37:1", "line:34:1", "line:3:1", "line:0:1",
	}
	for _, s := range bad {
		if !panics(func() { ParseWagers(s) }) {
			t.Fatalf("ParseWagers(%q) should panic", s)
		}
	}
}

func TestStreetsAndLines(t *testing.T) {
	street, _ := ParseWagers("street:13:10")
	for n := 0; n < Pockets; n++ {
		want := int64(0)
		if n >= 13 && n <= 15 {
			want = 120
		}
		if got := Payout(street, n); got != want {
			t.Fatalf("street 13 pays %d on %d, want %d", got, n, want)
		}
	}
	line, _ := ParseWagers("line:13:10")
	for n := 0; n < Pockets; n++ {
		want := int64(0)
		if n >= 13 && n <= 18 {
			want = 60
		}
		if got := Payout(line, n); got != want {
			t.Fatalf("line 13 pays %d on %d, want %d", got, n, want)
		}
	}
	ws, _ := ParseWagers("street:34:5,line:31:5")
	if wagersString(ws) != "street:34:5,line:31:5" {
		t.Fatalf("round trip: %s", wagersString(ws))
	}
}

func TestPayout(t *testing.T) {
	ws, _ := ParseWagers("straight:17:10,red:10")
	if p := Payout(ws, 17); p != 360 { // 17 is black
		t.Fatalf("Payout(17) = %d, want 360", p)
	}
	if p := Payout(ws, 1); p != 20 {
		t.Fatalf("Payout(1) = %d, want 20", p)
	}
	if p := Payout(ws, 0); p != 0 {
		t.Fatalf("Payout(0) = %d, want 0", p)
	}
	if m := MaxPayout(ws); m != 360 {
		t.Fatalf("MaxPayout = %d, want 360", m)
	}
	ws2, _ := ParseWagers("straight:18:10,red:10,dozen:2:10")
	if m := MaxPayout(ws2); m != 410 { // 18 is red and in dozen 2
		t.Fatalf("MaxPayout = %d, want 410", m)
	}
}

// --- chips --------------------------------------------------------------

func TestFaucetCooldown(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	if b := Faucet(cross(cur)); b != FaucetAmount {
		t.Fatalf("balance %d", b)
	}
	if revive(func() { Faucet(cross(cur)) }) == nil {
		t.Fatal("second faucet within cooldown should fail")
	}
	testing.SkipHeights(FaucetCooldown)
	if b := Faucet(cross(cur)); b != 2*FaucetAmount {
		t.Fatalf("balance after cooldown %d", b)
	}
}

func TestHouseOnly(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(alice))
	for i, fn := range []func(){
		func() { FundBank(cross(cur), 10) },
		func() { OpenRound(cross(cur), commitOf(seedHex(1))) },
		func() { Advance(cross(cur), seedHex(1), commitOf(seedHex(2))) },
	} {
		if revive(fn) == nil {
			t.Fatalf("case %d: non-house call should fail", i)
		}
	}
}

// --- rounds -------------------------------------------------------------

func TestFullRound(cur realm, t *testing.T) {
	seed := setupRound(cur, t)

	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	PlaceBet(cross(cur), 1, "alice-seed", "straight:17:10,red:20")
	if revive(func() { PlaceBet(cross(cur), 1, "again", "red:1") }) == nil {
		t.Fatal("second bet in the same round should fail")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Faucet(cross(cur))
	PlaceBet(cross(cur), 1, "bob-seed", "black:50")

	if reserved != 360+100 {
		t.Fatalf("reserved = %d, want 460", reserved)
	}
	testing.SetRealm(testing.NewUserRealm(house))
	if revive(func() { Reveal(cross(cur), 1, seed) }) == nil {
		t.Fatal("reveal while open should fail")
	}

	testing.SkipHeights(BettingBlocks)
	testing.SetRealm(testing.NewUserRealm(alice))
	if revive(func() { PlaceBet(cross(cur), 1, "late", "red:1") }) == nil {
		t.Fatal("bet after close should fail")
	}
	testing.SetRealm(testing.NewUserRealm(house))
	if revive(func() { Reveal(cross(cur), 1, seedHex(2)) }) == nil {
		t.Fatal("wrong seed should fail")
	}
	Reveal(cross(cur), 1, seed)

	nA := expectNumber(seed, 1, alice, "alice-seed")
	nB := expectNumber(seed, 1, bob, "bob-seed")
	wsA, _ := ParseWagers("straight:17:10,red:20")
	wsB, _ := ParseWagers("black:50")
	payA, payB := Payout(wsA, nA), Payout(wsB, nB)

	if got := getPlayer(alice).Balance; got != FaucetAmount-30+payA {
		t.Fatalf("alice balance %d, want %d (n=%d)", got, FaucetAmount-30+payA, nA)
	}
	if got := getPlayer(bob).Balance; got != FaucetAmount-50+payB {
		t.Fatalf("bob balance %d, want %d (n=%d)", got, FaucetAmount-50+payB, nB)
	}
	if reserved != 0 {
		t.Fatalf("reserved = %d after reveal, want 0", reserved)
	}
	if bank != 100000+80-payA-payB {
		t.Fatalf("bank = %d, want %d", bank, 100000+80-payA-payB)
	}
	r := getRound(1)
	if r.Bets[0].Result != nA || r.Bets[0].Status != BetSettled {
		t.Fatal("bet not settled with the derived number")
	}
	if revive(func() { Reveal(cross(cur), 1, seed) }) == nil {
		t.Fatal("double reveal should fail")
	}
	if totalSpins != 2 || numberCounts[nA] == 0 {
		t.Fatal("stats not updated")
	}
}

func TestAdvance(cur realm, t *testing.T) {
	seed := setupRound(cur, t)
	testing.SetRealm(testing.NewUserRealm(house))
	if revive(func() { OpenRound(cross(cur), commitOf(seedHex(2))) }) == nil {
		t.Fatal("cannot open a new round while the current one is open")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	PlaceBet(cross(cur), 1, "s", "red:1")
	testing.SkipHeights(BettingBlocks)
	testing.SetRealm(testing.NewUserRealm(house))
	if id := Advance(cross(cur), seed, commitOf(seedHex(2))); id != 2 {
		t.Fatalf("Advance() = %d, want 2", id)
	}
	if !getRound(1).Revealed() || currentRound != 2 || lastRevealed != 1 {
		t.Fatal("Advance did not reveal 1 and open 2")
	}
}

func TestEmptyRoundWaitsForFirstBet(cur realm, t *testing.T) {
	setupRound(cur, t)
	testing.SkipHeights(BettingBlocks * 50)
	if ph := getRound(1).Phase(runtime.ChainHeight()); ph != "open" {
		t.Fatalf("empty round phase %q, want open", ph)
	}
	if !strings.Contains(StateJSON(), `"closesAt":0`) {
		t.Fatalf("closesAt should be 0: %s", StateJSON())
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	PlaceBet(cross(cur), 1, "s", "red:1")
	want := runtime.ChainHeight() + BettingBlocks
	if getRound(1).ClosesAt != want {
		t.Fatalf("ClosesAt = %d, want %d", getRound(1).ClosesAt, want)
	}
	testing.SkipHeights(BettingBlocks)
	if ph := getRound(1).Phase(runtime.ChainHeight()); ph != "closed" {
		t.Fatalf("phase %q, want closed", ph)
	}
}

func TestTimeout(cur realm, t *testing.T) {
	seed := setupRound(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	PlaceBet(cross(cur), 1, "s", "straight:5:10")

	testing.SkipHeights(BettingBlocks)
	if revive(func() { ClaimTimeout(cross(cur), 1) }) == nil {
		t.Fatal("claim before the timeout should fail")
	}
	testing.SkipHeights(RevealTimeout + 1)

	testing.SetRealm(testing.NewUserRealm(house))
	if revive(func() { Reveal(cross(cur), 1, seed) }) == nil {
		t.Fatal("reveal after the timeout should fail")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	if revive(func() { ClaimTimeout(cross(cur), 1) }) == nil {
		t.Fatal("bob has no bet to claim")
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	if got := ClaimTimeout(cross(cur), 1); got != 360 {
		t.Fatalf("timeout payout %d, want 360", got)
	}
	if getPlayer(alice).Balance != FaucetAmount-10+360 || reserved != 0 {
		t.Fatal("timeout accounting wrong")
	}
	if revive(func() { ClaimTimeout(cross(cur), 1) }) == nil {
		t.Fatal("double claim should fail")
	}
	testing.SetRealm(testing.NewUserRealm(house))
	if id := OpenRound(cross(cur), commitOf(seedHex(2))); id != 2 {
		t.Fatalf("OpenRound after expiry = %d", id)
	}
}

func TestBankMustCoverBets(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(house))
	FundBank(cross(cur), 100)
	OpenRound(cross(cur), commitOf(seedHex(1)))
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	// Max payout 360 > bank 100 + stake 10.
	if revive(func() { PlaceBet(cross(cur), 1, "s", "straight:0:10") }) == nil {
		t.Fatal("bet the bank cannot cover should fail")
	}
	PlaceBet(cross(cur), 1, "s", "red:10") // 20 <= 110: fine
}

func TestBetValidation(cur realm, t *testing.T) {
	setupRound(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	if revive(func() { PlaceBet(cross(cur), 1, "s", "red:10") }) == nil {
		t.Fatal("bet without chips should fail")
	}
	Faucet(cross(cur))
	for i, fn := range []func(){
		func() { PlaceBet(cross(cur), 2, "s", "red:10") },                         // unknown round
		func() { PlaceBet(cross(cur), 1, "", "red:10") },                          // empty seed
		func() { PlaceBet(cross(cur), 1, "with space", "red:10") },                // space
		func() { PlaceBet(cross(cur), 1, strings.Repeat("x", 65), "red:10") },     // long seed
		func() { PlaceBet(cross(cur), 1, "s", "purple:10") },                      // bad wager
	} {
		if revive(fn) == nil {
			t.Fatalf("case %d should fail", i)
		}
	}
}

func TestRoundRing(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(house))
	FundBank(cross(cur), 100000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	first := map[int]*Round{}
	for i := 0; i < RoundSlots+5; i++ {
		s := seedHex(byte(i))
		testing.SetRealm(testing.NewUserRealm(house))
		OpenRound(cross(cur), commitOf(s))
		testing.SetRealm(testing.NewUserRealm(alice))
		PlaceBet(cross(cur), currentRound, "s", "red:1")
		testing.SkipHeights(BettingBlocks)
		testing.SetRealm(testing.NewUserRealm(house))
		Reveal(cross(cur), currentRound, s)
		slot := int(currentRound % RoundSlots)
		if i < RoundSlots {
			first[slot] = roundRing[slot]
		} else if roundRing[slot] != first[slot] {
			t.Fatal("a ring slot must reuse its Round object, not allocate a new one")
		}
	}
	if getRound(1) != nil || getRound(5) != nil || getRound(6) == nil || getRound(uint64(RoundSlots+5)) == nil {
		t.Fatal("the ring must keep exactly the last RoundSlots rounds")
	}
	if r := getRound(6); r.ID != 6 || r.Seed == "" || len(r.Bets) != 1 {
		t.Fatalf("round 6 not intact: %+v", r)
	}
	if reserved != 0 {
		t.Fatalf("reserved = %d", reserved)
	}
	hist := getPlayer(alice).RecentRounds()
	if len(hist) != MaxPlayerHistory || hist[0] != uint64(RoundSlots+5) || hist[MaxPlayerHistory-1] != uint64(RoundSlots+5-MaxPlayerHistory+1) {
		t.Fatalf("player history = %v", hist)
	}
}

func TestBetObjectsAreReused(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(house))
	FundBank(cross(cur), 100000)
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	var firstBet *Bet
	for i := 0; i <= RoundSlots; i++ {
		s := seedHex(byte(i + 1))
		testing.SetRealm(testing.NewUserRealm(house))
		OpenRound(cross(cur), commitOf(s))
		testing.SetRealm(testing.NewUserRealm(alice))
		PlaceBet(cross(cur), currentRound, "s", "red:1")
		r := getRound(currentRound)
		if i == 0 {
			firstBet = r.Bets[0]
		}
		if i == RoundSlots {
			if r.Bets[0] != firstBet {
				t.Fatal("a bet in a reused slot must reuse the old Bet object")
			}
			if b := r.Bets[0]; b.Result != -1 || b.Status != BetPending || b.Payout != 0 {
				t.Fatalf("reused bet not reset: %+v", b)
			}
		}
		testing.SkipHeights(BettingBlocks)
		testing.SetRealm(testing.NewUserRealm(house))
		Reveal(cross(cur), currentRound, s)
	}
}

func TestRingPaysUnclaimedTimeouts(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(house))
	FundBank(cross(cur), 100000)
	OpenRound(cross(cur), commitOf(seedHex(200)))
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	PlaceBet(cross(cur), 1, "s", "straight:7:10") // max payout 360
	// The house never reveals round 1; alice never claims.
	testing.SkipHeights(BettingBlocks + RevealTimeout + 1)
	for i := 2; i <= RoundSlots+1; i++ {
		s := seedHex(byte(i))
		testing.SetRealm(testing.NewUserRealm(house))
		OpenRound(cross(cur), commitOf(s)) // opening slot 1 again settles round 1
		if i == RoundSlots+1 {
			break
		}
		testing.SetRealm(testing.NewUserRealm(bob))
		if i == 2 {
			Faucet(cross(cur))
		}
		PlaceBet(cross(cur), currentRound, "s", "red:1")
		testing.SkipHeights(BettingBlocks)
		testing.SetRealm(testing.NewUserRealm(house))
		Reveal(cross(cur), currentRound, s)
	}
	if got := getPlayer(alice).Balance; got != FaucetAmount-10+360 {
		t.Fatalf("alice balance %d: her unclaimed timeout must be paid when the slot is reused", got)
	}
	if reserved != 0 {
		t.Fatalf("reserved = %d", reserved)
	}
}

// --- views --------------------------------------------------------------

func TestJSONViews(cur realm, t *testing.T) {
	seed := setupRound(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	PlaceBet(cross(cur), 1, "abc", "red:10")

	st := StateJSON()
	for _, want := range []string{`"bank":100010`, `"currentRound":1`, `"phase":"open"`, `"seed":null`, `"bettingBlocks":12`} {
		if !strings.Contains(st, want) {
			t.Fatalf("StateJSON missing %s: %s", want, st)
		}
	}
	testing.SkipHeights(BettingBlocks)
	testing.SetRealm(testing.NewUserRealm(house))
	Reveal(cross(cur), 1, seed)

	rj := RoundJSON(1)
	for _, want := range []string{`"seed":"` + seed + `"`, `"clientSeed":"abc"`, `"status":"settled"`} {
		if !strings.Contains(rj, want) {
			t.Fatalf("RoundJSON missing %s: %s", want, rj)
		}
	}
	if RoundJSON(99) != "null" {
		t.Fatal("unknown round should be null")
	}
	pj := PlayerJSON(alice)
	if !strings.Contains(pj, `"round":1`) || !strings.Contains(pj, `"address":"`+alice.String()+`"`) {
		t.Fatalf("PlayerJSON: %s", pj)
	}
	if !strings.Contains(StatsJSON(), `"spins":1`) {
		t.Fatalf("StatsJSON: %s", StatsJSON())
	}
}

func TestRender(cur realm, t *testing.T) {
	seed := setupRound(cur, t)
	testing.SetRealm(testing.NewUserRealm(alice))
	Faucet(cross(cur))
	PlaceBet(cross(cur), 1, "`x`|y", "red:10")
	home := Render("")
	if !strings.Contains(home, "Round **#1**") || !strings.Contains(home, "$help&func=PlaceBet") {
		t.Fatalf("home:\n%s", home)
	}
	testing.SkipHeights(BettingBlocks)
	testing.SetRealm(testing.NewUserRealm(house))
	Reveal(cross(cur), 1, seed)
	rd := Render("round/1")
	if !strings.Contains(rd, "sha256(S) == C`: ✅") {
		t.Fatalf("round page:\n%s", rd)
	}
	if strings.Contains(rd, "| `x`|y |") {
		t.Fatalf("client seed not sanitized:\n%s", rd)
	}
	for _, p := range []string{"player/" + alice.String(), "player/nope", "stats", "round/abc", "round/42", "zzz"} {
		if Render(p) == "" {
			t.Fatalf("empty render for %q", p)
		}
	}
}
