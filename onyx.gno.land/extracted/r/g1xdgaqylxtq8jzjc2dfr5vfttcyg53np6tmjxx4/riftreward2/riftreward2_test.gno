package riftreward2

import "testing"

const (
	alice = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	bob   = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"
)

func reset() {
	pool = 0
	earned = map[string]int64{}
	runs = map[string]int64{}
	week = 0
	weekUsed = 0
	wWeek = map[string]int64{}
	wUsed = map[string]int64{}
	totalPaid = 0
	totalGiven = 0
}

func TestClaimNeedsRunAndChainTime(t *testing.T) {
	reset()
	fund(100 * G)
	now := int64(10 * WeekSec)
	if _, err := claim(alice, 60, G, now); err != ErrNoRun {
		t.Fatal("claim without StartRun must fail")
	}
	startRun(alice, now)
	if _, err := claim(alice, 600, G, now+100); err != ErrTooLong {
		t.Fatal("longer than chain time must fail")
	}
	amt, err := claim(alice, 300, G, now+300)
	if err != nil || amt != 5*RatePerMin {
		t.Fatalf("5 minutes -> 0.05 G, got %d %v", amt, err)
	}
	if _, err := claim(alice, 10, G, now+400); err != ErrNoRun {
		t.Fatal("run is single use")
	}
	if earned[alice] != amt || pool != 100*G-amt {
		t.Fatal("books")
	}
}

func TestRunCapWalletCapAndWant(t *testing.T) {
	reset()
	fund(100 * G)
	now := int64(10 * WeekSec)
	startRun(alice, now)
	if amt, _ := claim(alice, 3000, G, now+3000); amt != RunCap {
		t.Fatalf("run cap: %d", amt)
	}
	startRun(alice, now+3000)
	if amt, _ := claim(alice, 3000, 20000, now+6000); amt != 20000 {
		t.Fatalf("want limits the grant: %d", amt)
	}
	for i := int64(0); i < 10; i++ {
		startRun(alice, now+7000+i*4000)
		claim(alice, 3000, G, now+7000+i*4000+3000)
	}
	if earned[alice] != WalletWeek {
		t.Fatalf("wallet weekly cap: %d", earned[alice])
	}
	startRun(alice, now+WeekSec)
	if amt, _ := claim(alice, 3000, G, now+WeekSec+3000); amt != RunCap {
		t.Fatalf("new week resets wallet cap: %d", amt)
	}
}

func TestWeeklyPoolRunsOut(t *testing.T) {
	reset()
	fund(100 * G)
	now := int64(10 * WeekSec)
	roll(now)
	weekUsed = WeekPool - 30000
	startRun(bob, now)
	if amt, _ := claim(bob, 3000, G, now+3000); amt != 30000 {
		t.Fatalf("only the rest of the weekly pool: %d", amt)
	}
	startRun(alice, now)
	if amt, err := claim(alice, 3000, G, now+3000); amt != 0 || err != nil {
		t.Fatalf("weekly pool empty -> 0 without error: %d %v", amt, err)
	}
	reset()
	fund(40000)
	startRun(alice, now)
	if amt, _ := claim(alice, 3000, G, now+3000); amt != 40000 || pool != 0 {
		t.Fatalf("cannot exceed the funded pool: %d", amt)
	}
}

func TestWithdrawMinimum(t *testing.T) {
	reset()
	earned[alice] = MinWithdraw - 1
	if _, err := takeAll(alice); err != ErrTooSmall {
		t.Fatal("below minimum")
	}
	earned[alice] = MinWithdraw + 5
	amt, err := takeAll(alice)
	if err != nil || amt != MinWithdraw+5 || earned[alice] != 0 || totalPaid != amt {
		t.Fatal("withdraw all")
	}
}
