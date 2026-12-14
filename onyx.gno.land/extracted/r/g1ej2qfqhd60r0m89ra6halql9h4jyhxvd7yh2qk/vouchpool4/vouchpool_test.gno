package vouchpool4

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
