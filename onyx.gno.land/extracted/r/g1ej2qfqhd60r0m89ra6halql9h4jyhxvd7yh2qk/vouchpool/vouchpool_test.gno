package vouchpool

import "testing"

// These tests cover the pure helpers only. Realm-context behaviour (callers,
// sent coins, banker transfers) is exercised with gnodev; see README.md.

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

func TestThresholdTakenOnlyCountsLiveDeposits(t *testing.T) {
	now := int64(1000)
	expiredAt := now - ExpirySeconds - 1 // created long enough ago to be expired
	p := &Post{Deposits: []*DepositRecord{
		{Threshold: 3, Status: statusActive, CreatedAt: now},
		{Threshold: 5, Status: statusReleased, CreatedAt: now},
		{Threshold: 7, Status: statusReclaimed, CreatedAt: now},
		{Threshold: 11, Status: statusActive, CreatedAt: expiredAt},
	}}
	if !thresholdTaken(p, 3, now) {
		t.Fatalf("a live threshold must be taken")
	}
	if thresholdTaken(p, 5, now) {
		t.Fatalf("a released threshold must not block reuse")
	}
	if thresholdTaken(p, 7, now) {
		t.Fatalf("a reclaimed threshold must be free to reuse")
	}
	if thresholdTaken(p, 11, now) {
		t.Fatalf("an expired threshold must be free to reuse")
	}
	if thresholdTaken(p, 9, now) {
		t.Fatalf("an unused threshold must be free")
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
