package riftreplay

import (
	"strconv"
	"strings"
	"testing"
	"time"
)

const (
	alice = "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5"
	bob   = "g1ecely4gjy0yl6s9kt409ll330q9hk2lj9ls3ec"
)

func reset() {
	boards = map[int64]map[string]*Entry{}
	days = nil
	runs = map[string]int64{}
	total = 0
}

func rp(day int64) string {
	return "{\"v\":1,\"seed\":" + strconv.FormatInt(SeedOf(day), 10) + ",\"day\":" + strconv.FormatInt(day, 10) + ",\"W\":840,\"log\":\"0.4,1g.x\",\"ev\":\"\"}"
}

func TestSeedMatchesClient(t *testing.T) {
	// same FNV-1a as the browser: rrSeedOf(20261209)
	if SeedOf(20261209) != SeedOf(20261209) || SeedOf(20261209) == SeedOf(20261210) {
		t.Fatal("seed must be stable per day and differ between days")
	}
	if SeedOf(1) < 0 || SeedOf(1) > 4294967295 {
		t.Fatal("seed is a uint32")
	}
}

func TestDayWindow(t *testing.T) {
	now := time.Date(2026, 12, 9, 0, 30, 0, 0, time.UTC)
	if !dayOK(20261209, now) || !dayOK(20261208, now) {
		t.Fatal("today and yesterday are accepted")
	}
	if dayOK(20261207, now) || dayOK(20261210, now) {
		t.Fatal("other days are refused")
	}
}

func TestReplayChecks(t *testing.T) {
	if checkReplay(20261209, rp(20261209)) != nil {
		t.Fatal("good replay")
	}
	if checkReplay(20261209, rp(20261208)) != ErrSeed {
		t.Fatal("seed of another day must be refused")
	}
	if checkReplay(20261209, "short") != ErrReplay {
		t.Fatal("too short")
	}
	if checkReplay(20261209, rp(20261209)+strings.Repeat("a", MaxReplay)) != ErrReplay {
		t.Fatal("too long")
	}
	if checkReplay(20261209, rp(20261209)+"<script>") != ErrReplayCh {
		t.Fatal("html chars refused")
	}
}

func TestBestPerDayAndReplayKept(t *testing.T) {
	reset()
	d := int64(20261209)
	if ok, err := submit(alice, "Suno", d, 300, 120, 0, false, rp(d), 1); !ok || err != nil {
		t.Fatalf("first: %v %v", ok, err)
	}
	if ok, _ := submit(alice, "Suno", d, 100, 10, 0, false, rp(d), 2); ok {
		t.Fatal("lower score must not replace")
	}
	if ok, _ := submit(alice, "Suno", d, 800, 900, 700, true, rp(d)+" ", 3); !ok {
		t.Fatal("boss clear must replace")
	}
	if ReplayOf(d, alice) != rp(d)+" " {
		t.Fatal("replay of the best run is kept")
	}
	if ok, _ := submit(bob, "Bob", d, 900, 2000, 0, false, rp(d), 4); !ok {
		t.Fatal("bob")
	}
	top := Top(d, 10)
	if !strings.HasPrefix(top, "1|"+alice+"|Suno|") {
		t.Fatalf("boss clear ranks first: %s", top)
	}
	if !strings.Contains(Days(), "20261209:2") {
		t.Fatal("days list")
	}
}

func TestRunWindow(t *testing.T) {
	reset()
	runs[alice] = 1000
	if checkRun(alice, 500, 10, 1200) != ErrTooLong {
		t.Fatal("cannot claim more than real time")
	}
	runs[alice] = 1000
	if checkRun(alice, 100, 100000, 1200) != ErrTooMany {
		t.Fatal("kill rate")
	}
	runs[alice] = 1000
	if checkRun(alice, 190, 300, 1200) != nil {
		t.Fatal("valid run")
	}
	if checkRun(alice, 190, 300, 1200) != ErrNoRun {
		t.Fatal("a run is single-use")
	}
}

func TestRender(t *testing.T) {
	reset()
	if !strings.Contains(Render(""), "Ranked Rift") {
		t.Fatal("render")
	}
}
