package vouchpool8

import "testing"

// These tests cover the pure helpers only. Realm-context behaviour (callers,
// sent coins, banker transfers) is exercised with gnodev; see README.md.

const hashA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const hashB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

func TestValidHash(t *testing.T) {
	if !validHash(hashA) {
		t.Fatalf("64 lowercase hex characters must be accepted")
	}
	if !validHash("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef") {
		t.Fatalf("all hex digits must be accepted")
	}
	bad := []string{
		"",
		"abc",
		hashA + "a",                      // 65 characters
		hashA[:63],                       // 63 characters
		"A" + hashA[1:],                  // uppercase
		"g" + hashA[1:],                  // not hex
		" " + hashA[1:],                  // space
		"123456789012345678901234567890", // a raw Telegram ID is not a hash
	}
	for _, s := range bad {
		if validHash(s) {
			t.Fatalf("validHash(%q) must be false", s)
		}
	}
}

func TestLinkOnePersonOneAddress(t *testing.T) {
	holder := map[string]string{}
	owner := map[string]string{}

	if msg := link(holder, owner, "g1alice", hashA); msg != "" {
		t.Fatalf("first link must work, got %q", msg)
	}
	if msg := link(holder, owner, "g1alice", hashA); msg != "" {
		t.Fatalf("repeating the same pair must be accepted, got %q", msg)
	}
	if msg := link(holder, owner, "g1bob", hashA); msg == "" {
		t.Fatalf("a second address for the same person must be refused")
	}
	if msg := link(holder, owner, "g1alice", hashB); msg == "" {
		t.Fatalf("a second person on the same address must be refused")
	}
	if holder[hashA] != "g1alice" || owner["g1alice"] != hashA {
		t.Fatalf("a refused link must not change the existing pair")
	}
	if _, ok := owner["g1bob"]; ok {
		t.Fatalf("a refused link must leave no trace")
	}
	if _, ok := holder[hashB]; ok {
		t.Fatalf("a refused link must leave no trace")
	}
}

func TestUnlinkAllowsRelinking(t *testing.T) {
	holder := map[string]string{}
	owner := map[string]string{}
	link(holder, owner, "g1alice", hashA)

	unlink(holder, owner, "g1alice")
	if len(holder) != 0 || len(owner) != 0 {
		t.Fatalf("unlink must clear both maps")
	}
	unlink(holder, owner, "g1nobody") // must not panic on an unknown address

	if msg := link(holder, owner, "g1alice2", hashA); msg != "" {
		t.Fatalf("after unlinking, the same person can use a new address, got %q", msg)
	}
}

func TestJsonStr(t *testing.T) {
	got := jsonStr("a\"b\\c\nd")
	want := "\"a\\\"b\\\\c\\nd\""
	if got != want {
		t.Fatalf("jsonStr = %s, want %s", got, want)
	}
	if jsonStr("") != "\"\"" {
		t.Fatalf("empty string must become two quotes")
	}
	if jsonStr("héllo") != "\"héllo\"" {
		t.Fatalf("multi-byte characters must pass through unchanged")
	}
}

func TestPointsFor(t *testing.T) {
	cases := []struct {
		amount int64
		want   int64
	}{
		{MinDeposit, 1},
		{MinDeposit + 999999, 1},
		{3 * MinDeposit, 3},
		{10 * MinDeposit, 10},
	}
	for _, c := range cases {
		if got := pointsFor(c.amount); got != c.want {
			t.Fatalf("pointsFor(%d) = %d, want %d", c.amount, got, c.want)
		}
	}
}

func TestIsExpired(t *testing.T) {
	d := &DepositRecord{CreatedAt: 1000}
	if isExpired(d, 1000+ExpirySeconds) {
		t.Fatalf("deposit must still be locked at exactly 7 days")
	}
	if !isExpired(d, 1000+ExpirySeconds+1) {
		t.Fatalf("deposit must be expired one second after 7 days")
	}
}

func TestReleasedCount(t *testing.T) {
	p := &Post{Deposits: []*DepositRecord{
		{Status: statusReleased},
		{Status: statusReclaimed},
		{Status: statusActive},
		{Status: statusReleased},
	}}
	if got := releasedCount(p); got != 2 {
		t.Fatalf("releasedCount = %d, want 2", got)
	}
	if releasedCount(&Post{}) != 0 {
		t.Fatalf("a post with no deposits has no released deposits")
	}
}

func TestFundingBlock(t *testing.T) {
	now := int64(1000)
	expiredAt := now - ExpirySeconds - 1

	if msg := fundingBlock(&Post{}, now); msg != "" {
		t.Fatalf("a fresh post must accept a deposit, got %q", msg)
	}
	if msg := fundingBlock(&Post{Closed: true}, now); msg == "" {
		t.Fatalf("a closed post must refuse")
	}

	waiting := &Post{Deposits: []*DepositRecord{{Status: statusActive, CreatedAt: now}}}
	if msg := fundingBlock(waiting, now); msg == "" {
		t.Fatalf("a live deposit must block the next one")
	}

	expired := &Post{Deposits: []*DepositRecord{{Status: statusActive, CreatedAt: expiredAt}}}
	if msg := fundingBlock(expired, now); msg != "" {
		t.Fatalf("an expired deposit must not block the next donor, got %q", msg)
	}

	reclaimed := &Post{Deposits: []*DepositRecord{
		{Status: statusReclaimed}, {Status: statusReclaimed}, {Status: statusReclaimed},
	}}
	if msg := fundingBlock(reclaimed, now); msg != "" {
		t.Fatalf("reclaimed deposits must not use up slots, got %q", msg)
	}

	one := &Post{Deposits: []*DepositRecord{{Status: statusReleased}}}
	if msg := fundingBlock(one, now); msg != "" {
		t.Fatalf("after one release a second deposit is allowed, got %q", msg)
	}

	two := &Post{Deposits: []*DepositRecord{{Status: statusReleased}, {Status: statusReleased}}}
	if msg := fundingBlock(two, now); msg == "" {
		t.Fatalf("after two releases the post takes no more deposits")
	}
}

func TestLiveCount(t *testing.T) {
	now := int64(1000)
	expiredAt := now - ExpirySeconds - 1
	p := &Post{Deposits: []*DepositRecord{
		{Status: statusActive, CreatedAt: now},
		{Status: statusActive, CreatedAt: expiredAt},
		{Status: statusReleased, CreatedAt: now},
	}}
	if got := liveCount(p, now); got != 1 {
		t.Fatalf("liveCount = %d, want 1", got)
	}
	if got := activeCount(p); got != 2 {
		t.Fatalf("activeCount = %d, want 2", got)
	}
}

func TestActiveCount(t *testing.T) {
	p := &Post{Deposits: []*DepositRecord{
		{Status: statusActive},
		{Status: statusActive},
		{Status: statusReleased},
		{Status: statusReclaimed},
	}}
	if got := activeCount(p); got != 2 {
		t.Fatalf("activeCount = %d, want 2", got)
	}
}

func TestFundingBlockFrozen(t *testing.T) {
	if msg := fundingBlock(&Post{Frozen: true}, 1000); msg == "" {
		t.Fatalf("a frozen post must refuse deposits")
	}
}

func TestProofLocked(t *testing.T) {
	if proofLocked(&Post{}) {
		t.Fatalf("a fresh post's proof can still be edited")
	}
	if !proofLocked(&Post{Vouches: 1}) {
		t.Fatalf("a vouch must lock the proof")
	}
	if !proofLocked(&Post{Deposits: []*DepositRecord{{Status: statusActive}}}) {
		t.Fatalf("a deposit must lock the proof")
	}
	// A reclaimed deposit still counts: people already relied on this proof.
	if !proofLocked(&Post{Deposits: []*DepositRecord{{Status: statusReclaimed}}}) {
		t.Fatalf("a reclaimed deposit must keep the proof locked")
	}
}

func TestCanReclaimNow(t *testing.T) {
	now := int64(1000)
	fresh := &DepositRecord{Status: statusActive, CreatedAt: now}
	old := &DepositRecord{Status: statusActive, CreatedAt: now - ExpirySeconds - 1}

	if canReclaimNow(&Post{}, fresh, now) {
		t.Fatalf("a live deposit on a normal post is locked")
	}
	if !canReclaimNow(&Post{}, old, now) {
		t.Fatalf("an expired deposit can be reclaimed")
	}
	if !canReclaimNow(&Post{Frozen: true}, fresh, now) {
		t.Fatalf("a frozen post lets donors reclaim early")
	}
	released := &DepositRecord{Status: statusReleased, CreatedAt: now}
	if canReclaimNow(&Post{Frozen: true}, released, now) {
		t.Fatalf("a released deposit cannot be reclaimed")
	}
	gone := &DepositRecord{Status: statusReclaimed, CreatedAt: now}
	if canReclaimNow(&Post{Frozen: true}, gone, now) {
		t.Fatalf("a reclaimed deposit cannot be reclaimed twice")
	}
}

func TestFlagBlock(t *testing.T) {
	author := address("g1author")
	donor := address("g1donor")
	p := &Post{
		Author:   author,
		Flaggers: map[string]bool{},
		Deposits: []*DepositRecord{{Donor: donor, Status: statusActive}},
	}

	if msg := flagBlock(p, "g1author", true); msg == "" {
		t.Fatalf("the author cannot flag their own post")
	}
	if msg := flagBlock(p, "g1stranger", false); msg == "" {
		t.Fatalf("a stranger who is not a voucher or donor cannot flag")
	}
	if msg := flagBlock(p, "g1stranger", true); msg != "" {
		t.Fatalf("an eligible voucher can flag, got %q", msg)
	}
	if msg := flagBlock(p, "g1donor", false); msg != "" {
		t.Fatalf("a donor can flag, got %q", msg)
	}

	p.Flaggers["g1donor"] = true
	if msg := flagBlock(p, "g1donor", false); msg == "" {
		t.Fatalf("one flag per address")
	}

	p.Deposits[0].Status = statusReclaimed
	if msg := flagBlock(&Post{Author: author, Flaggers: map[string]bool{}, Deposits: p.Deposits}, "g1donor", false); msg == "" {
		t.Fatalf("a donor who reclaimed their deposit can no longer flag")
	}

	released := &Post{Author: author, Flaggers: map[string]bool{},
		Deposits: []*DepositRecord{{Donor: donor, Status: statusReleased}}}
	if msg := flagBlock(released, "g1donor", false); msg != "" {
		t.Fatalf("a donor whose deposit was released can still flag, got %q", msg)
	}

	if msg := flagBlock(&Post{Author: author, Closed: true, Flaggers: map[string]bool{}}, "g1stranger", true); msg == "" {
		t.Fatalf("a closed post cannot be flagged")
	}
	if msg := flagBlock(&Post{Author: author, Frozen: true, Flaggers: map[string]bool{}}, "g1stranger", true); msg == "" {
		t.Fatalf("a frozen post is already frozen")
	}
}

func TestFeeFor(t *testing.T) {
	cases := []struct{ amount, fee int64 }{
		{1000000, 20000}, // 1 GNOT -> 0.02 GNOT
		{3000000, 60000}, // 3 GNOT -> 0.06 GNOT
		{2500000, 50000}, // 2.5 GNOT
		{1234567, 24691}, // rounds down
		{0, 0},
		{49, 0}, // too small to earn a fee
	}
	for _, c := range cases {
		if got := feeFor(c.amount); got != c.fee {
			t.Fatalf("feeFor(%d) = %d, want %d", c.amount, got, c.fee)
		}
		if got := feeFor(c.amount); got < 0 || got > c.amount {
			t.Fatalf("fee %d is outside 0..%d", got, c.amount)
		}
	}
	// The author and the app always add up to the whole deposit.
	for _, a := range []int64{1000000, 1234567, 99999999} {
		fee := feeFor(a)
		if (a-fee)+fee != a {
			t.Fatalf("split of %d does not add up", a)
		}
	}
}

func TestAppealBlock(t *testing.T) {
	author := address("g1author")
	p := &Post{Author: author, Frozen: true}

	if msg := appealBlock(p, "g1stranger", "this is a mistake"); msg == "" {
		t.Fatalf("only the author can appeal")
	}
	if msg := appealBlock(p, "g1author", ""); msg == "" {
		t.Fatalf("an appeal needs a reason")
	}
	long := ""
	for i := 0; i < MaxAppealLen+1; i++ {
		long += "x"
	}
	if msg := appealBlock(p, "g1author", long); msg == "" {
		t.Fatalf("a reason over %d characters is too long", MaxAppealLen)
	}
	if msg := appealBlock(p, "g1author", "the bill is genuine"); msg != "" {
		t.Fatalf("the author of a frozen post can appeal: %s", msg)
	}

	notFrozen := &Post{Author: author}
	if msg := appealBlock(notFrozen, "g1author", "reason"); msg == "" {
		t.Fatalf("a post that is not frozen cannot be appealed")
	}

	p.AppealState = appealPending
	if msg := appealBlock(p, "g1author", "reason"); msg == "" {
		t.Fatalf("an appeal can be filed only once")
	}
	p.AppealState = appealDenied
	if msg := appealBlock(p, "g1author", "reason"); msg == "" {
		t.Fatalf("a denied appeal cannot be filed again")
	}
}

func TestAppealName(t *testing.T) {
	cases := map[int]string{
		appealNone:    "none",
		appealPending: "pending",
		appealUpheld:  "upheld",
		appealDenied:  "denied",
	}
	for state, want := range cases {
		if got := appealName(state); got != want {
			t.Fatalf("appealName(%d) = %s, want %s", state, got, want)
		}
	}
}

func TestValidContact(t *testing.T) {
	good := []string{"ada@example.com", "ada.o@mail.example.co", "+234 803 123 4567", "0803-123-4567", "(555) 123-4567"}
	bad := []string{"", "ada", "ada@", "@example.com", "ada@example", "ada @example.com", "12345", "call me maybe", "+23480312345678901234", "080+3123456"}
	for _, c := range good {
		if !validContact(c) {
			t.Fatalf("%q should be accepted", c)
		}
	}
	for _, c := range bad {
		if validContact(c) {
			t.Fatalf("%q should be refused", c)
		}
	}
}

func TestRemainingAndAmountBlock(t *testing.T) {
	g := int64(5000000) // 5 GNOT
	p := &Post{Goal: g}

	if remainingFor(p) != g {
		t.Fatalf("a new post still needs the whole goal")
	}
	if msg := amountBlock(p, g); msg != "" {
		t.Fatalf("the first donor can give the whole goal: %s", msg)
	}
	if msg := amountBlock(p, g+1); msg == "" {
		t.Fatalf("the first donor cannot give more than the goal")
	}
	if msg := amountBlock(p, MinDeposit-1); msg == "" {
		t.Fatalf("less than 1 GNOT is below the minimum")
	}

	// The first donor gives 3 of 5 GNOT and it is released: 2 GNOT stay reserved.
	p.Deposits = []*DepositRecord{{Amount: 3000000, Status: statusReleased}}
	if remainingFor(p) != 2000000 {
		t.Fatalf("2 GNOT should remain, got %d", remainingFor(p))
	}
	if msg := amountBlock(p, 2000000); msg != "" {
		t.Fatalf("the second donor can give the remainder: %s", msg)
	}
	if msg := amountBlock(p, 2000001); msg == "" {
		t.Fatalf("the second donor cannot give more than the remainder")
	}
	if msg := amountBlock(p, 1500000); msg == "" {
		t.Fatalf("the second donor cannot give less than the remainder")
	}
	if goalReached(p) {
		t.Fatalf("the goal is not reached yet")
	}

	// A reclaimed deposit does not count as funded.
	p.Deposits = append(p.Deposits, &DepositRecord{Amount: 2000000, Status: statusReclaimed})
	if remainingFor(p) != 2000000 {
		t.Fatalf("a reclaimed deposit must not reduce what is still needed")
	}

	// When less than 1 GNOT is left, that exact amount is allowed.
	p.Deposits = []*DepositRecord{{Amount: 4500000, Status: statusReleased}}
	if remainingFor(p) != 500000 {
		t.Fatalf("0.5 GNOT should remain")
	}
	if msg := amountBlock(p, 500000); msg != "" {
		t.Fatalf("the last 0.5 GNOT can be deposited: %s", msg)
	}
	if msg := amountBlock(p, 400000); msg == "" {
		t.Fatalf("a deposit below what is left and below 1 GNOT is refused")
	}

	// Fully funded.
	p.Deposits = []*DepositRecord{{Amount: g, Status: statusReleased}}
	if !goalReached(p) || remainingFor(p) != 0 {
		t.Fatalf("the goal is reached")
	}
	if msg := fundingBlock(p, 0); msg == "" {
		t.Fatalf("a post that reached its goal takes no more deposits")
	}
}
