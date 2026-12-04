package roundpot

import (
	"chain"
	"chain/banker"
	"testing"

	"gno.land/p/g18t3rteanr4a4h0y209g0xj6muwunjux2prscw2/potlogic"
)

// fakeBanker records every SendCoins call instead of moving real
// coins, so the full circle lifecycle can be tested off-chain.
type sendRecord struct {
	from, to address
	amount   int64
	denom    string
}

type fakeBanker struct {
	sends []sendRecord
}

func (f *fakeBanker) GetCoins(addr address) chain.Coins { return nil }
func (f *fakeBanker) GetCoin(addr address, denom string) int64 {
	return 0
}
func (f *fakeBanker) SendCoins(from, to address, amt chain.Coins) {
	for _, c := range amt {
		f.sends = append(f.sends, sendRecord{from: from, to: to, amount: c.Amount, denom: c.Denom})
	}
}
func (f *fakeBanker) TotalCoin(denom string) int64 { return 0 }
func (f *fakeBanker) IssueCoin(addr address, denom string, amount int64) {
	panic("not used in tests")
}
func (f *fakeBanker) RemoveCoin(addr address, denom string, amount int64) {
	panic("not used in tests")
}

// compile-time check that fakeBanker satisfies the realm's payout API.
var _ banker.Banker = &fakeBanker{}

const (
	alice   = address("g1alice000000000000000000000000000000000")
	bob     = address("g1bob00000000000000000000000000000000000")
	carol   = address("g1carol000000000000000000000000000000000")
	dave    = address("g1dave0000000000000000000000000000000000")
	realmAd = address("g1roundpot00000000000000000000000000000")
)

func reset() { circles = nil }

func mustCreate(t *testing.T, creator address, name string, deposit int64, seats int) uint64 {
	id, err := createCircle(creator, name, deposit, seats)
	if err != nil {
		t.Fatalf("createCircle: %v", err)
	}
	return id
}

func TestFullLifecycle(t *testing.T) {
	reset()
	fb := &fakeBanker{}
	id := mustCreate(t, alice, "Friday Samity", 2_000_000, 3)

	c, _ := findCircle(id)
	if c.Status != potlogic.StatusOpen {
		t.Fatalf("new circle status = %s, want OPEN", c.Status)
	}
	if err := joinCircle(bob, id); err != nil {
		t.Fatalf("bob join: %v", err)
	}
	if c.Status != potlogic.StatusOpen {
		t.Fatalf("circle with open seats status = %s, want OPEN", c.Status)
	}
	if err := joinCircle(carol, id); err != nil {
		t.Fatalf("carol join: %v", err)
	}
	if c.Status != potlogic.StatusActive || c.Round != 1 {
		t.Fatalf("full circle status/round = %s/%d, want ACTIVE/1", c.Status, c.Round)
	}

	// Round 1: pot goes to alice (first to join). The payout must
	// fire exactly once, on the final contribution.
	for i, m := range []address{alice, bob, carol} {
		to, amt, err := contribute(fb, realmAd, m, id, 2_000_000)
		if err != nil {
			t.Fatalf("round 1 contribute %d: %v", i, err)
		}
		if i < 2 && (to != "" || amt != 0) {
			t.Fatalf("early payout on contribution %d: %s/%d", i, to, amt)
		}
		if i == 2 && (to != alice || amt != 6_000_000) {
			t.Fatalf("round 1 payout = %s/%d, want alice/6000000", to, amt)
		}
	}
	// Round 2: pot to bob. Round 3: pot to carol, then COMPLETED.
	for _, want := range []address{bob, carol} {
		for _, m := range []address{alice, bob, carol} {
			_, _, err := contribute(fb, realmAd, m, id, 2_000_000)
			if err != nil {
				t.Fatalf("contribute: %v", err)
			}
		}
		if fb.sends[len(fb.sends)-1].to != want {
			t.Fatalf("payout went to %s, want %s", fb.sends[len(fb.sends)-1].to, want)
		}
	}
	if c.Status != potlogic.StatusCompleted {
		t.Fatalf("final status = %s, want COMPLETED", c.Status)
	}
	if c.TotalPaidOut != 18_000_000 {
		t.Fatalf("total paid out = %d, want 18000000", c.TotalPaidOut)
	}
	if len(fb.sends) != 3 {
		t.Fatalf("banker sends = %d, want 3", len(fb.sends))
	}
	for _, s := range fb.sends {
		if s.from != realmAd || s.denom != "ugnot" || s.amount != 6_000_000 {
			t.Fatalf("bad send record: %+v", s)
		}
	}
	if got := LockedUgnot(); got != 0 {
		t.Fatalf("locked after completion = %d, want 0", got)
	}
	// A completed circle takes no more money.
	if _, _, err := contribute(fb, realmAd, alice, id, 2_000_000); err == nil {
		t.Fatal("contribution to completed circle accepted")
	}
}

func TestLockedAccounting(t *testing.T) {
	reset()
	fb := &fakeBanker{}
	id := mustCreate(t, alice, "Crew Pot", 1_000_000, 2)
	if err := joinCircle(bob, id); err != nil {
		t.Fatal(err)
	}
	if _, _, err := contribute(fb, realmAd, alice, id, 1_000_000); err != nil {
		t.Fatal(err)
	}
	if got := LockedUgnot(); got != 1_000_000 {
		t.Fatalf("locked mid-round = %d, want 1000000", got)
	}
}

func TestContributionGuards(t *testing.T) {
	reset()
	fb := &fakeBanker{}
	id := mustCreate(t, alice, "Guards", 1_000_000, 2)

	// Not yet active: bob has not joined.
	if _, _, err := contribute(fb, realmAd, alice, id, 1_000_000); err == nil {
		t.Fatal("contribution to OPEN circle accepted")
	}
	if err := joinCircle(bob, id); err != nil {
		t.Fatal(err)
	}
	// Non-member cannot contribute.
	if _, _, err := contribute(fb, realmAd, dave, id, 1_000_000); err == nil {
		t.Fatal("non-member contribution accepted")
	}
	// Wrong amounts are rejected, both ways.
	if _, _, err := contribute(fb, realmAd, alice, id, 999_999); err == nil {
		t.Fatal("underpayment accepted")
	}
	if _, _, err := contribute(fb, realmAd, alice, id, 1_000_001); err == nil {
		t.Fatal("overpayment accepted")
	}
	// Double contribution in the same round is rejected.
	if _, _, err := contribute(fb, realmAd, alice, id, 1_000_000); err != nil {
		t.Fatal(err)
	}
	if _, _, err := contribute(fb, realmAd, alice, id, 1_000_000); err == nil {
		t.Fatal("double contribution accepted")
	}
}

func TestMembershipGuards(t *testing.T) {
	reset()
	id := mustCreate(t, alice, "Seats", 1_000_000, 2)
	if err := joinCircle(alice, id); err == nil {
		t.Fatal("creator joining own circle twice accepted")
	}
	if err := joinCircle(bob, id); err != nil {
		t.Fatal(err)
	}
	// Circle is now ACTIVE/full: no more joins, no leaving, no cancel.
	if err := joinCircle(carol, id); err == nil {
		t.Fatal("join into full circle accepted")
	}
	if err := leaveCircle(bob, id); err == nil {
		t.Fatal("leave from active circle accepted")
	}
	if err := cancelCircle(alice, id); err == nil {
		t.Fatal("cancel of active circle accepted")
	}
}

func TestLeaveAndCancelWhileOpen(t *testing.T) {
	reset()
	id := mustCreate(t, alice, "Open Pot", 1_000_000, 3)
	if err := joinCircle(bob, id); err != nil {
		t.Fatal(err)
	}
	if err := leaveCircle(alice, id); err == nil {
		t.Fatal("creator leave accepted (must cancel instead)")
	}
	if err := leaveCircle(bob, id); err != nil {
		t.Fatalf("member leave while open: %v", err)
	}
	if err := cancelCircle(bob, id); err == nil {
		t.Fatal("cancel by non-creator accepted")
	}
	if err := cancelCircle(alice, id); err != nil {
		t.Fatalf("creator cancel while open: %v", err)
	}
	c, _ := findCircle(id)
	if c.Status != potlogic.StatusCancelled {
		t.Fatalf("status = %s, want CANCELLED", c.Status)
	}
	if err := joinCircle(carol, id); err == nil {
		t.Fatal("join into cancelled circle accepted")
	}
}

func TestCreateValidation(t *testing.T) {
	reset()
	if _, err := createCircle(alice, "bad|name", 1_000_000, 3); err == nil {
		t.Fatal("invalid name accepted")
	}
	if _, err := createCircle(alice, "Tiny", 10, 3); err == nil {
		t.Fatal("deposit below minimum accepted")
	}
	if _, err := createCircle(alice, "Solo", 1_000_000, 1); err == nil {
		t.Fatal("1-seat circle accepted")
	}
	if _, err := findCircle(99); err == nil {
		t.Fatal("unknown circle id resolved")
	}
}

func TestGetCircleFormat(t *testing.T) {
	reset()
	id := mustCreate(t, alice, "Format Pot", 1_000_000, 2)
	got := GetCircle(id)
	want := "RP1|1|OPEN|Format Pot|" + string(alice) + "|1000000|1|2|0|0|0|0"
	if got != want {
		t.Fatalf("GetCircle = %q, want %q", got, want)
	}
	if got := GetMembers(id); got != string(alice) {
		t.Fatalf("GetMembers = %q, want creator only", got)
	}
	if got := GetCircle(42); got != "RP1|error|circle not found" {
		t.Fatalf("GetCircle(unknown) = %q", got)
	}
}
