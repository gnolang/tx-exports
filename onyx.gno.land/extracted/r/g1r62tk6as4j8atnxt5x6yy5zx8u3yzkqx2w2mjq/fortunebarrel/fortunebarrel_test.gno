package fortunebarrel

import (
	"chain/runtime"
	"strings"
	"testing"
)

var (
	alice = address("g1dmt3sa5ucvecxuhf3j6ne5r0e3z4x7h6c03xc0")
	bob   = address("g1akeqsvhucjt8gf5yupyzjxsjd29wv8fayng37c")
	carol = address("g1r62tk6as4j8atnxt5x6yy5zx8u3yzkqx2w2mjq")
)

// resetState restores the realm's package-level state to a fresh barrel.
func resetState() {
	ledger = nil
	totalDraws = 0
	counts = make([]int, len(fortunes))
	drawers = nil
	drawCounts = make(map[address]int)
}

func TestFortunesCount(t *testing.T) {
	if len(fortunes) != 24 {
		t.Fatalf("expected exactly 24 fortunes, got %d", len(fortunes))
	}
	seen := make(map[string]bool)
	for i, f := range fortunes {
		if f == "" {
			t.Fatalf("fortune %d is empty", i)
		}
		if seen[f] {
			t.Fatalf("fortune %d is a duplicate: %q", i, f)
		}
		seen[f] = true
	}
}

func TestPickFortuneDeterministic(t *testing.T) {
	for _, h := range []int64{0, 1, 123, 100000} {
		a := pickFortune(alice, h)
		b := pickFortune(alice, h)
		if a != b {
			t.Fatalf("pickFortune not deterministic at height %d: %d != %d", h, a, b)
		}
	}
}

func TestPickFortuneInRange(t *testing.T) {
	callers := []address{alice, bob, carol}
	for _, c := range callers {
		for h := int64(0); h < 500; h++ {
			idx := pickFortune(c, h)
			if idx < 0 || idx >= len(fortunes) {
				t.Fatalf("pickFortune(%s, %d) = %d, out of range", c, h, idx)
			}
		}
	}
}

func TestPickFortuneVariesWithHeight(t *testing.T) {
	distinct := make(map[int]bool)
	for h := int64(1); h <= 240; h++ {
		distinct[pickFortune(alice, h)] = true
	}
	if len(distinct) < 8 {
		t.Fatalf("expected at least 8 distinct fortunes over 240 heights, got %d", len(distinct))
	}
}

func TestPickFortuneVariesWithCaller(t *testing.T) {
	differ := false
	for h := int64(1); h <= 100; h++ {
		if pickFortune(alice, h) != pickFortune(bob, h) {
			differ = true
			break
		}
	}
	if !differ {
		t.Fatalf("two different callers drew identical sequences over 100 heights")
	}
}

func TestRecordDrawTallies(t *testing.T) {
	resetState()
	recordDraw(alice, 3, 100)
	recordDraw(alice, 3, 101)
	recordDraw(bob, 5, 102)

	if totalDraws != 3 {
		t.Fatalf("totalDraws = %d, want 3", totalDraws)
	}
	if counts[3] != 2 || counts[5] != 1 {
		t.Fatalf("counts wrong: counts[3]=%d counts[5]=%d", counts[3], counts[5])
	}
	sum := 0
	for _, c := range counts {
		sum += c
	}
	if sum != totalDraws {
		t.Fatalf("sum(counts) = %d, want %d", sum, totalDraws)
	}
	if drawCounts[alice] != 2 || drawCounts[bob] != 1 {
		t.Fatalf("drawCounts wrong: alice=%d bob=%d", drawCounts[alice], drawCounts[bob])
	}
	if len(drawers) != 2 || drawers[0] != alice || drawers[1] != bob {
		t.Fatalf("drawers order wrong: %v", drawers)
	}
	if len(ledger) != 3 || ledger[2].caller != bob || ledger[2].height != 102 {
		t.Fatalf("ledger wrong: %+v", ledger)
	}
}

func TestLedgerCap(t *testing.T) {
	resetState()
	for i := 0; i < maxLedger+10; i++ {
		recordDraw(alice, i%len(fortunes), int64(1000+i))
	}
	if len(ledger) != maxLedger {
		t.Fatalf("ledger len = %d, want cap %d", len(ledger), maxLedger)
	}
	last := ledger[len(ledger)-1]
	if last.height != int64(1000+maxLedger+9) {
		t.Fatalf("ledger does not retain the most recent draws; last height %d", last.height)
	}
	if totalDraws != maxLedger+10 {
		t.Fatalf("totalDraws = %d, want %d", totalDraws, maxLedger+10)
	}
}

func TestDrawRecordsLedger(cur realm, t *testing.T) {
	resetState()
	testing.SetHeight(777)
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetOriginCaller(alice)

	got := Draw(cross(cur))

	found := false
	for _, f := range fortunes {
		if got == f {
			found = true
		}
	}
	if !found {
		t.Fatalf("Draw returned %q, which is not in the fortune list", got)
	}
	if totalDraws != 1 || len(ledger) != 1 {
		t.Fatalf("after one Draw: totalDraws=%d ledger=%d, want 1/1", totalDraws, len(ledger))
	}
	d := ledger[0]
	if d.caller != alice {
		t.Fatalf("ledger caller = %s, want %s", d.caller, alice)
	}
	if d.height != 777 {
		t.Fatalf("ledger height = %d, want 777", d.height)
	}
	if d.height != runtime.ChainHeight() {
		t.Fatalf("ledger height %d != chain height %d", d.height, runtime.ChainHeight())
	}
	if fortunes[d.fortune] != got {
		t.Fatalf("ledger fortune %q != returned fortune %q", fortunes[d.fortune], got)
	}
	if counts[d.fortune] != 1 || drawCounts[alice] != 1 {
		t.Fatalf("tallies not updated: counts=%d drawCounts=%d", counts[d.fortune], drawCounts[alice])
	}
}

func TestDrawTwiceLedgerGrows(cur realm, t *testing.T) {
	resetState()
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginCaller(bob)

	Draw(cross(cur))
	testing.SkipHeights(1)
	Draw(cross(cur))

	if totalDraws != 2 || len(ledger) != 2 {
		t.Fatalf("after two Draws: totalDraws=%d ledger=%d, want 2/2", totalDraws, len(ledger))
	}
	if ledger[1].height != ledger[0].height+1 {
		t.Fatalf("heights not recorded in order: %d then %d", ledger[0].height, ledger[1].height)
	}
	if drawCounts[bob] != 2 {
		t.Fatalf("drawCounts[bob] = %d, want 2", drawCounts[bob])
	}
}

func TestRarestFortune(t *testing.T) {
	resetState()
	if r := rarestFortune(); r != -1 {
		t.Fatalf("rarestFortune on empty barrel = %d, want -1", r)
	}
	recordDraw(alice, 7, 1)
	recordDraw(alice, 7, 2)
	recordDraw(bob, 9, 3)
	if r := rarestFortune(); r != 9 {
		t.Fatalf("rarestFortune = %d, want 9", r)
	}
}

func TestLuckiestPatrons(t *testing.T) {
	resetState()
	recordDraw(alice, 0, 1)
	recordDraw(bob, 1, 2)
	recordDraw(bob, 2, 3)
	recordDraw(carol, 3, 4)
	recordDraw(carol, 4, 5)
	recordDraw(carol, 5, 6)

	top := luckiestPatrons(2)
	if len(top) != 2 || top[0] != carol || top[1] != bob {
		t.Fatalf("luckiestPatrons(2) = %v, want [carol bob]", top)
	}
	all := luckiestPatrons(10)
	if len(all) != 3 || all[2] != alice {
		t.Fatalf("luckiestPatrons(10) = %v, want 3 patrons with alice last", all)
	}
}

func TestRenderEmpty(t *testing.T) {
	resetState()
	page := Render("")
	for _, want := range []string{"The Fortune Barrel", "Total draws so far:** 0", "untouched"} {
		if !strings.Contains(page, want) {
			t.Fatalf("empty Render missing %q\npage:\n%s", want, page)
		}
	}
}

func TestRenderAfterDraws(t *testing.T) {
	resetState()
	recordDraw(alice, 0, 42)
	recordDraw(alice, 0, 43)
	recordDraw(bob, 1, 44)

	page := Render("")
	for _, want := range []string{
		"The Fortune Barrel",
		"Total draws so far:** 3",
		fortunes[0],
		fortunes[1],
		string(alice),
		"block 44",
		"Luckiest patrons",
		"Rarest fortune drawn",
	} {
		if !strings.Contains(page, want) {
			t.Fatalf("Render missing %q\npage:\n%s", want, page)
		}
	}
}
