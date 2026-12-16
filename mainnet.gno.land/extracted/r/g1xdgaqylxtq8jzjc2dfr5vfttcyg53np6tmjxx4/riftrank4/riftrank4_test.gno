package riftrank4

import (
	"strings"
	"testing"
)

const (
	alice = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	bob   = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"
)

func reset() { best = map[string]*Entry{}; runs = map[string]int64{} }

func TestKeepsBestOnly(t *testing.T) {
	reset()
	if ok, err := submit(alice, "Suno", 1, 300, 120, false, 0, 0, 1); !ok || err != nil {
		t.Fatalf("first submit: %v %v", ok, err)
	}
	if ok, _ := submit(alice, "Suno2", 0, 100, 10, false, 0, 0, 2); ok {
		t.Fatal("lower score must not replace")
	}
	if best[alice].Name != "Suno2" || best[alice].Stage != 1 {
		t.Fatalf("name update only: %+v", best[alice])
	}
	if ok, _ := submit(alice, "Suno", 2, 850, 5, true, 840, 0, 3); !ok || best[alice].Stage != 2 {
		t.Fatal("higher score must replace")
	}
}

func TestOrderAndTop(t *testing.T) {
	reset()
	submit(alice, "A", 0, 600, 200, false, 0, 0, 1)
	submit(bob, "B", 1, 860, 10, false, 850, 0, 2)
	top := Top(10)
	ls := strings.Split(strings.TrimSpace(top), "\n")
	if len(ls) != 2 || !strings.HasPrefix(ls[0], "1|"+bob+"|B|") {
		t.Fatalf("order: %q", top)
	}
	if !strings.HasPrefix(RankOf(alice), "2|") || RankOf("g1nobody") != "" || Count() != 2 {
		t.Fatal("rankof/count")
	}
}

func TestRejectsBadInput(t *testing.T) {
	reset()
	if _, err := submit(alice, "x", 6, 10, 1, false, 0, 0, 1); err != ErrRange {
		t.Fatal("stage range")
	}
	if _, err := submit(alice, "x", 0, 99999, 1, false, 0, 0, 1); err != ErrRange {
		t.Fatal("time range")
	}
	if _, err := submit(alice, "a|b", 0, 1, 1, false, 0, 0, 1); err != ErrName {
		t.Fatal("pipe in name")
	}
	if _, err := submit(alice, "이름이아주아주아주아주아주아주길어요요", 0, 1, 1, false, 0, 0, 1); err != ErrName {
		t.Fatal("long name")
	}
	if ok, err := submit(alice, "", 0, 1, 1, false, 0, 0, 1); !ok || err != nil || best[alice].Name != "Pilot" {
		t.Fatal("empty name -> Pilot")
	}
	if Count() != 1 {
		t.Fatal("bad input must not store")
	}
}

func TestRunChecks(t *testing.T) {
	reset()
	if err := checkRun(alice, 10, 1, 100); err != ErrNoRun {
		t.Fatal("submit without StartRun must fail")
	}
	startRun(alice, 1000)
	if err := checkRun(alice, 600, 10, 1100); err != ErrTooLong {
		t.Fatal("600s claimed after 100s real must fail")
	}
	if err := checkRun(alice, 100, 99999, 1100); err != ErrTooMany {
		t.Fatal("impossible kills must fail")
	}
	if err := checkRun(alice, 120, 300, 1100); err != nil {
		t.Fatalf("valid run within slack: %v", err)
	}
	if err := checkRun(alice, 120, 300, 1100); err != ErrNoRun {
		t.Fatal("run must be single use")
	}
	startRun(bob, 0)
	if err := checkRun(bob, 10, 1, MaxRun+1); err != ErrExpired {
		t.Fatal("old run must expire")
	}
	if RunOf(bob) != 0 {
		t.Fatal("expired run must be removed")
	}
}

func TestBossTimeRanksFirst(t *testing.T) {
	reset()
	// 보스를 600초에 잡은 사람이, 보스 없이 오래 버틴 사람보다 위
	submit(alice, "Slow", 0, 1200, 5000, false, 0, 0, 1)
	submit(bob, "Boss", 0, 900, 10, false, 800, 0, 2)
	ls := strings.Split(strings.TrimSpace(Top(10)), "\n")
	if !strings.HasPrefix(ls[0], "1|"+bob+"|") {
		t.Fatalf("boss clear must rank first: %q", ls)
	}
	// 둘 다 보스를 잡으면 더 빨리 잡은 사람이 위
	reset()
	submit(alice, "A", 0, 900, 10, false, 800, 0, 1)
	submit(bob, "B", 0, 900, 9000, false, 850, 3000, 2)
	if !strings.HasPrefix(strings.TrimSpace(Top(10)), "1|"+alice+"|") {
		t.Fatal("faster boss clear must win")
	}
	// 보스 시간이 같으면 버틴 시간, 그다음 처치+미니게임
	if Score(1000, 0, 500, 0) <= Score(999, 99999, 500, 50000) {
		t.Fatal("survival must beat points")
	}
	if Score(900, 10, 500, 100) <= Score(900, 10, 500, 50) {
		t.Fatal("mini points must count")
	}
}

func TestBossAndMiniRange(t *testing.T) {
	reset()
	if _, err := submit(alice, "x", 0, 100, 1, false, 200, 0, 1); err != ErrRange {
		t.Fatal("boss time after survival time must fail")
	}
	if _, err := submit(alice, "x", 0, 100, 1, false, 0, MaxMini+1, 1); err != ErrRange {
		t.Fatal("mini range")
	}
	if Score(MaxTime, MaxKills, 1, MaxMini) > MaxScore {
		t.Fatal("max score fits")
	}
}

func TestBossBeforeItAppearsIsRejected(t *testing.T) {
	reset()
	if _, err := submit(alice, "x", 0, 1, 1, false, 1, 0, 1); err != ErrRange {
		t.Fatal("boss=1 right after StartRun must fail")
	}
	if _, err := submit(alice, "x", 0, 900, 1, false, BossMin-1, 0, 1); err != ErrRange {
		t.Fatal("boss before 13:00 must fail")
	}
	if ok, err := submit(alice, "x", 0, 900, 1, false, BossMin, 0, 1); !ok || err != nil {
		t.Fatal("boss at 13:00 is fine")
	}
}
