package riftrank4

import (
	"strings"
	"testing"
)

const carol = "g1u7y667z64x2h7vc6fmpcprgey4ck233jaww9zq"

func resetWeek() {
	reset()
	weekBest = map[int64]map[string]*Entry{}
	prize = map[int64]int64{}
	paid = map[int64]string{}
	voided = map[int64][]string{}
	challs = map[int64][]string{}
	totalPaid = 0
	admin = bob
}

// t0: 어떤 주의 한가운데
var t0 = weekEnd(2900) - 3*24*3600

func TestWeeklyBoardKeepsBestPerWeek(t *testing.T) {
	resetWeek()
	w := weekOf(t0)
	submit(alice, "A", 0, 900, 10, false, 0, 0, t0)
	submit(alice, "A", 0, 600, 10, false, 0, 0, t0+10) // 더 낮음: 그 주 기록 그대로
	if weekBest[w][alice].Sec != 900 {
		t.Fatal("weekly best kept")
	}
	submit(alice, "A", 0, 300, 10, false, 0, 0, weekEnd(w)+10) // 다음 주: 따로 셈
	if weekBest[w+1][alice] == nil || weekBest[w+1][alice].Sec != 300 {
		t.Fatal("next week has its own board")
	}
}

func TestPayoutOnlyAfterDisputeWindow(t *testing.T) {
	resetWeek()
	w := weekOf(t0)
	if fundWeek(w, 0, t0) != ErrNoFunds || fundWeek(w-1, 5, t0) != ErrWeek {
		t.Fatal("fund rules")
	}
	must(fundWeek(w, 20_000_000, t0))
	submit(alice, "A", 0, 900, 10, false, 800, 0, t0)
	submit(bob, "B", 0, 900, 10, false, 0, 0, t0)
	if _, _, err := payout(w, weekEnd(w)+10); err != ErrTooSoon {
		t.Fatal("no payout during the dispute window")
	}
	now := weekEnd(w) + DisputeSec
	to, amt, err := payout(w, now)
	if err != nil || len(to) != 2 || to[0] != alice || amt[0] != 5_000_000 || amt[1] != 4_000_000 {
		t.Fatalf("top 2 paid by share: %v %v %v", to, amt, err)
	}
	if prize[weekOf(now)] != 11_000_000 {
		t.Fatalf("unused shares roll into the running week: %d", prize[weekOf(now)])
	}
	if _, _, err := payout(w, now+1); err != ErrPaid {
		t.Fatal("pays once")
	}
}

func TestChallengeAndVoid(t *testing.T) {
	resetWeek()
	w := weekOf(t0)
	must(fundWeek(w, 10_000_000, t0))
	submit(alice, "Cheat", 0, 3600, 10, false, 780, 0, t0)
	submit(carol, "Fair", 0, 1200, 10, false, 0, 0, t0)
	if challenge(carol, w, alice, "", t0) != ErrReason || challenge(carol, w, bob, "x", t0) != ErrNoEntry {
		t.Fatal("challenge rules")
	}
	must(challenge(carol, w, alice, "replay does not match", t0))
	if void(carol, w, alice, "no", t0) != ErrNotAdmin {
		t.Fatal("only admin voids")
	}
	must(void(bob, w, alice, "time does not match the replay", weekEnd(w)+60))
	if best[alice] != nil || weekBest[w][alice] != nil {
		t.Fatal("voided run leaves both boards")
	}
	if void(bob, w, carol, "late", weekEnd(w)+DisputeSec) != ErrPaid {
		t.Fatal("nobody can change the week after the dispute window")
	}
	to, _, _ := payout(w, weekEnd(w)+DisputeSec)
	if len(to) != 1 || to[0] != carol {
		t.Fatalf("voided run is not paid: %v", to)
	}
	if r := renderWeek(weekEnd(w) + 100); !strings.Contains(r, "voided by admin: "+alice) || !strings.Contains(r, "challenge: "+carol) {
		t.Fatalf("challenges and voids are public: %s", r)
	}
}

func TestBossOneCannotWinTheWeek(t *testing.T) {
	resetWeek()
	if _, err := submit(alice, "x", 0, 1, 1, false, 1, 0, t0); err != ErrRange {
		t.Fatal("boss=1 right after StartRun is refused")
	}
	if len(weekBest[weekOf(t0)]) != 0 {
		t.Fatal("refused run is not on the weekly board")
	}
}
