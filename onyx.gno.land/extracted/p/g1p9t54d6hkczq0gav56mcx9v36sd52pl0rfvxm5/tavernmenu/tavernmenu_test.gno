package tavernmenu

import "testing"

func TestMenuCountAndLookup(t *testing.T) {
	if Count() != 8 {
		t.Fatalf("expected 8 menu items, got %d", Count())
	}
	it, ok := GetItem(5)
	if !ok {
		t.Fatal("item 5 should exist")
	}
	if it.Name != "Traveller's Pie" || it.Price != 21 {
		t.Fatalf("unexpected item 5: %+v", it)
	}
	if _, ok := GetItem(99); ok {
		t.Fatal("item 99 should not exist")
	}
	if _, ok := GetItem(0); ok {
		t.Fatal("item 0 should not exist")
	}
}

func TestFreeWater(t *testing.T) {
	it, ok := GetItem(8)
	if !ok || it.Price != 0 {
		t.Fatalf("well water must be free, got %+v ok=%v", it, ok)
	}
}

func TestDiceRollRange(t *testing.T) {
	for seed := int64(-50); seed < 200; seed++ {
		face := DiceRoll(seed)
		if face < 1 || face > 6 {
			t.Fatalf("seed %d gave face %d, out of 1-6", seed, face)
		}
	}
	if DiceRoll(0) != 1 || DiceRoll(5) != 6 || DiceRoll(6) != 1 {
		t.Fatal("dice mapping changed unexpectedly")
	}
}

func TestBardLineDeterministic(t *testing.T) {
	a := BardLine(42)
	b := BardLine(42)
	if a != b || a == "" {
		t.Fatalf("bard line not deterministic: %q vs %q", a, b)
	}
	if BardLineCount() < 3 {
		t.Fatal("bard should know at least 3 verses")
	}
}

func TestSuggestedTip(t *testing.T) {
	if SuggestedTip(0) != 0 || SuggestedTip(-5) != 0 {
		t.Fatal("no tip on an empty tab")
	}
	if SuggestedTip(100) != 10 || SuggestedTip(25) != 2 {
		t.Fatal("tip should be 10% rounded down")
	}
}

func TestFormatMenu(t *testing.T) {
	m := FormatMenu()
	if len(m) == 0 {
		t.Fatal("menu markdown is empty")
	}
}
