package power

import "testing"

var half = Threshold{Num: 1, Den: 2}

func TestReviewerExample(t *testing.T) {
	// 40 / 35 / 25, more than half to pass: Pass 2, Block 2 (not 1).
	r := Analyze([]Holder{{"a", 40}, {"b", 35}, {"c", 25}}, nil, half, 2)
	if r.PassNumber != 2 || r.BlockNumber != 2 || r.Verdict != Amber {
		t.Fatalf("got pass=%d block=%d verdict=%s", r.PassNumber, r.BlockNumber, r.Verdict)
	}
}

func TestDelegationMakesRed(t *testing.T) {
	// Bob 30 + Ann 25 handed to Bob = 55: one controller passes alone.
	hs := []Holder{{"bob", 30}, {"ann", 25}, {"cy", 20}, {"di", 15}, {"ed", 10}}
	r := Analyze(hs, map[string]string{"ann": "bob"}, half, 2)
	if r.Verdict != Red || r.PassNumber != 1 || r.Controllers[0].ID != "bob" || r.Controllers[0].Weight != 55 {
		t.Fatalf("got verdict=%s pass=%d top=%s/%d", r.Verdict, r.PassNumber, r.Controllers[0].ID, r.Controllers[0].Weight)
	}
}

func TestChainDelegation(t *testing.T) {
	// a -> b -> c: c holds all three.
	r := Analyze([]Holder{{"a", 10}, {"b", 10}, {"c", 10}, {"d", 25}}, map[string]string{"a": "b", "b": "c"}, half, 2)
	if r.Controllers[0].ID != "c" || r.Controllers[0].Weight != 30 || r.Verdict != Red {
		t.Fatalf("got top=%s/%d verdict=%s", r.Controllers[0].ID, r.Controllers[0].Weight, r.Verdict)
	}
}

func TestLoopIsGrey(t *testing.T) {
	r := Analyze([]Holder{{"a", 10}, {"b", 10}}, map[string]string{"a": "b", "b": "a"}, half, 2)
	if r.Verdict != Grey {
		t.Fatalf("expected grey, got %s", r.Verdict)
	}
}

func TestUnknownDelegateIsGrey(t *testing.T) {
	r := Analyze([]Holder{{"a", 10}}, map[string]string{"a": "zz"}, half, 2)
	if r.Verdict != Grey {
		t.Fatalf("expected grey, got %s", r.Verdict)
	}
}

func TestEvenSplitGreen(t *testing.T) {
	// 5 equal holders, more than half: need 3, block 3 (2 hold 40%, rest 60% can pass).
	hs := []Holder{{"a", 1}, {"b", 1}, {"c", 1}, {"d", 1}, {"e", 1}}
	r := Analyze(hs, nil, half, 2)
	if r.PassNumber != 3 || r.BlockNumber != 3 || r.Verdict != Green {
		t.Fatalf("got pass=%d block=%d verdict=%s", r.PassNumber, r.BlockNumber, r.Verdict)
	}
}

func TestExactlyHalfDoesNotPass(t *testing.T) {
	// 50 / 50: one holder has exactly half, which is not "more than half".
	r := Analyze([]Holder{{"a", 50}, {"b", 50}}, nil, half, 1)
	if r.PassNumber != 2 || r.BlockNumber != 1 {
		t.Fatalf("got pass=%d block=%d", r.PassNumber, r.BlockNumber)
	}
}

func TestSupermajority(t *testing.T) {
	// Two thirds rule, 6 equal holders (like 6 T1 members): need 5 to pass, 2 to block.
	hs := []Holder{{"a", 3}, {"b", 3}, {"c", 3}, {"d", 3}, {"e", 3}, {"f", 3}}
	r := Analyze(hs, nil, Threshold{Num: 2, Den: 3}, 2)
	if r.PassNumber != 5 || r.BlockNumber != 2 {
		t.Fatalf("got pass=%d block=%d", r.PassNumber, r.BlockNumber)
	}
}

func TestBadInputsGrey(t *testing.T) {
	cases := []Result{
		Analyze(nil, nil, half, 2),
		Analyze([]Holder{{"a", 0}}, nil, half, 2),
		Analyze([]Holder{{"a", 5}, {"a", 5}}, nil, half, 2),
		Analyze([]Holder{{"a", -1}}, nil, half, 2),
		Analyze([]Holder{{"a", 5}}, nil, Threshold{Num: 1, Den: 1}, 2),
	}
	for i, r := range cases {
		if r.Verdict != Grey {
			t.Fatalf("case %d: expected grey, got %s", i, r.Verdict)
		}
	}
}

func TestSelfDelegationIgnored(t *testing.T) {
	r := Analyze([]Holder{{"a", 40}, {"b", 60}}, map[string]string{"a": "a"}, half, 2)
	if r.Verdict != Red || r.MaxHops != 0 || r.Controllers[0].ID != "b" {
		t.Fatalf("got verdict=%s hops=%d top=%s", r.Verdict, r.MaxHops, r.Controllers[0].ID)
	}
}

func TestZeroWeightMember(t *testing.T) {
	// A zero-weight member changes nothing but is still listed.
	r := Analyze([]Holder{{"a", 30}, {"b", 30}, {"c", 40}, {"z", 0}}, nil, half, 2)
	if r.PassNumber != 2 || len(r.Controllers) != 4 {
		t.Fatalf("got pass=%d controllers=%d", r.PassNumber, len(r.Controllers))
	}
}

func TestTopShareAndHops(t *testing.T) {
	// ann -> carol -> bob: 2 hops; bob ends with 48 of 100 = 4800 bp, still not alone.
	hs := []Holder{{"ann", 10}, {"carol", 8}, {"bob", 30}, {"d", 26}, {"e", 26}}
	r := Analyze(hs, map[string]string{"ann": "carol", "carol": "bob"}, half, 2)
	if r.MaxHops != 2 || r.TopShareBP != 4800 || r.Verdict != Amber {
		t.Fatalf("got hops=%d top=%d verdict=%s", r.MaxHops, r.TopShareBP, r.Verdict)
	}
}

func TestBlockEasierThanPassUnderTwoThirds(t *testing.T) {
	// 34 / 33 / 33 with a two-thirds rule: one holder (34%) can block alone, but 2 are needed to pass.
	r := Analyze([]Holder{{"a", 34}, {"b", 33}, {"c", 33}}, nil, Threshold{Num: 2, Den: 3}, 2)
	if r.BlockNumber != 1 || r.PassNumber != 2 {
		t.Fatalf("got block=%d pass=%d", r.BlockNumber, r.PassNumber)
	}
}

func TestChainTooLongIsGrey(t *testing.T) {
	hs := []Holder{}
	d := map[string]string{}
	for i := 0; i < MaxChain+3; i++ {
		id := "m" + string(rune('A'+i))
		hs = append(hs, Holder{id, 1})
		if i > 0 {
			d["m"+string(rune('A'+i-1))] = id
		}
	}
	r := Analyze(hs, d, half, 2)
	if r.Verdict != Grey {
		t.Fatalf("expected grey, got %s", r.Verdict)
	}
}
