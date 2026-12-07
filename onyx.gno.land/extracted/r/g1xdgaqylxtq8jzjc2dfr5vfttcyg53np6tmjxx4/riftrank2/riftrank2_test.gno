package riftrank2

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
	if ok, err := submit(alice, "Suno", 1, 300, 120, false, 1); !ok || err != nil {
		t.Fatalf("first submit: %v %v", ok, err)
	}
	if ok, _ := submit(alice, "Suno2", 0, 100, 10, false, 2); ok {
		t.Fatal("lower score must not replace")
	}
	if best[alice].Name != "Suno2" || best[alice].Stage != 1 {
		t.Fatalf("name update only: %+v", best[alice])
	}
	if ok, _ := submit(alice, "Suno", 2, 50, 5, true, 3); !ok || best[alice].Stage != 2 {
		t.Fatal("higher score must replace")
	}
}

func TestOrderAndTop(t *testing.T) {
	reset()
	submit(alice, "A", 0, 600, 200, false, 1)
	submit(bob, "B", 1, 60, 10, false, 2)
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
	if _, err := submit(alice, "x", 6, 10, 1, false, 1); err != ErrRange {
		t.Fatal("stage range")
	}
	if _, err := submit(alice, "x", 0, 99999, 1, false, 1); err != ErrRange {
		t.Fatal("time range")
	}
	if _, err := submit(alice, "a|b", 0, 1, 1, false, 1); err != ErrName {
		t.Fatal("pipe in name")
	}
	if _, err := submit(alice, "이름이아주아주아주아주아주아주길어요요", 0, 1, 1, false, 1); err != ErrName {
		t.Fatal("long name")
	}
	if ok, err := submit(alice, "", 0, 1, 1, false, 1); !ok || err != nil || best[alice].Name != "Pilot" {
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
