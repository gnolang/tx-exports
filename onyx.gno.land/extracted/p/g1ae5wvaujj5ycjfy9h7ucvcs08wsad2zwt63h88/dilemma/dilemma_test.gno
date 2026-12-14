package dilemma

import "testing"

func mustParse(t *testing.T, code string) Strategy {
	t.Helper()
	s, err := Parse(code)
	if err != nil {
		t.Fatalf("parse %q: %v", code, err)
	}
	return s
}

func classicParams() Params {
	return Params{T: 5, R: 3, P: 1, S: 0, Rounds: 100}
}

func TestParseEncodeRoundTrip(t *testing.T) {
	for _, c := range Classics() {
		s := mustParse(t, c.Code)
		if got := Encode(s); got != c.Code {
			t.Fatalf("%s: got %q want %q", c.Name, got, c.Code)
		}
	}
	s := mustParse(t, "c01d01")
	if Encode(s) != "C01D01" {
		t.Fatalf("lowercase should canonicalize, got %q", Encode(s))
	}
}

func TestParseRejects(t *testing.T) {
	bad := []string{"", "C0", "C0", "X00", "C05", "C02", "C01D01C01D01C01D01", "C0D", "CCC"}
	for _, code := range bad {
		if _, err := Parse(code); err == nil {
			t.Fatalf("expected error for %q", code)
		}
	}
}

func TestTextbookPayoffs(t *testing.T) {
	p := classicParams()
	cases := []struct {
		a, b   string
		sa, sb int
	}{
		{"C01D01", "C01D01", 300, 300},
		{"D00", "D00", 100, 100},
		{"C00", "D00", 0, 500},
		{"C01D01", "D00", 99, 104},
		{"C01D11", "D00", 99, 104},
		{"C01D10", "D00", 50, 300},
		{"C01C02D02", "D00", 98, 108},
		{"C00", "C00", 300, 300},
		{"C01D01", "C00", 300, 300},
		{"D00", "C00", 500, 0},
	}
	for _, c := range cases {
		a, b := mustParse(t, c.a), mustParse(t, c.b)
		sa, sb := Play(a, b, p)
		if sa != c.sa || sb != c.sb {
			t.Fatalf("%s vs %s: got %d,%d want %d,%d", c.a, c.b, sa, sb, c.sa, c.sb)
		}
	}
}

type lcg struct{ state uint64 }

func (l *lcg) next(n int) int {
	l.state = l.state*6364136223846793005 + 1442695040888963407
	return int((l.state >> 33) % uint64(n))
}

func randomStrategy(r *lcg) Strategy {
	var s Strategy
	s.N = 1 + r.next(MaxStates)
	for i := 0; i < s.N; i++ {
		s.Act[i] = r.next(2)
		s.Next[i][0] = r.next(s.N)
		s.Next[i][1] = r.next(s.N)
	}
	return s
}

func bruteForce(a, b Strategy, p Params) (int, int) {
	sa, sb := 0, 0
	ta, tb := 0, 0
	for i := 0; i < p.Rounds; i++ {
		ma, mb := a.Act[sa], b.Act[sb]
		ra, rb := roundPayoff(ma, mb, p)
		ta += ra
		tb += rb
		sa, sb = a.Next[sa][mb], b.Next[sb][ma]
	}
	return ta, tb
}

func TestCycleDetectionMatchesBruteForce(t *testing.T) {
	r := &lcg{state: 42}
	roundsList := []int{1, 2, 3, 6, 7, 24, 25, 26, 27, 60, 100, 150, 499, 500}
	for i := 0; i < 400; i++ {
		a, b := randomStrategy(r), randomStrategy(r)
		for _, rounds := range roundsList {
			p := Params{T: 5, R: 3, P: 1, S: 0, Rounds: rounds}
			ga, gb := Play(a, b, p)
			wa, wb := bruteForce(a, b, p)
			if ga != wa || gb != wb {
				t.Fatalf("mismatch %s vs %s rounds %d: got %d,%d want %d,%d", Encode(a), Encode(b), rounds, ga, gb, wa, wb)
			}
		}
	}
}

func TestPlaySymmetry(t *testing.T) {
	r := &lcg{state: 7}
	p := classicParams()
	for i := 0; i < 200; i++ {
		a, b := randomStrategy(r), randomStrategy(r)
		x1, y1 := Play(a, b, p)
		y2, x2 := Play(b, a, p)
		if x1 != x2 || y1 != y2 {
			t.Fatalf("asymmetric result for %s and %s", Encode(a), Encode(b))
		}
	}
}

func TestMatrixExtendAndDrop(t *testing.T) {
	p := classicParams()
	var strats []Strategy
	for _, c := range Classics() {
		strats = append(strats, mustParse(t, c.Code))
	}
	full := Matrix(strats, p)
	partial := Matrix(strats[:len(strats)-1], p)
	extended := Extend(partial, strats, p)
	for i := range full {
		for j := range full {
			if full[i][j] != extended[i][j] {
				t.Fatalf("extend mismatch at %d,%d", i, j)
			}
		}
	}
	dropped := DropRow(full, 2)
	rest := append(append([]Strategy{}, strats[:2]...), strats[3:]...)
	want := Matrix(rest, p)
	for i := range want {
		for j := range want {
			if dropped[i][j] != want[i][j] {
				t.Fatalf("drop mismatch at %d,%d", i, j)
			}
		}
	}
}

func sum(v []int) int {
	t := 0
	for _, x := range v {
		t += x
	}
	return t
}

func TestDistributeConservesTotal(t *testing.T) {
	r := &lcg{state: 99}
	for i := 0; i < 500; i++ {
		n := 1 + r.next(12)
		w := make([]int64, n)
		for j := range w {
			w[j] = int64(r.next(100000))
		}
		out := distribute(w, ShareScale)
		if sum(out) != ShareScale {
			t.Fatalf("total %d for weights %v", sum(out), w)
		}
	}
}

func TestEvenly(t *testing.T) {
	for n := 1; n <= 12; n++ {
		if sum(Evenly(n)) != ShareScale {
			t.Fatalf("evenly %d does not sum", n)
		}
	}
	e := Evenly(7)
	if e[0] != 1429 || e[6] != 1428 {
		t.Fatalf("unexpected split %v", e)
	}
}

func buildClassics(t *testing.T) []Strategy {
	var strats []Strategy
	for _, c := range Classics() {
		strats = append(strats, mustParse(t, c.Code))
	}
	return strats
}

func TestReplicatorCooperatorsInvadeDefectors(t *testing.T) {
	p := classicParams()
	strats := []Strategy{mustParse(t, "D00"), mustParse(t, "C01D01")}
	m := Matrix(strats, p)
	shares := []int{5000, 5000}
	next := Replicate(shares, m)
	if sum(next) != ShareScale {
		t.Fatalf("shares do not sum: %v", next)
	}
	if next[1] <= shares[1] {
		t.Fatalf("tit for tat should grow against a half defector mix: %v", next)
	}
}

func TestReplicatorDefectorsEatCooperators(t *testing.T) {
	p := classicParams()
	strats := []Strategy{mustParse(t, "D00"), mustParse(t, "C00")}
	m := Matrix(strats, p)
	next := Replicate([]int{5000, 5000}, m)
	if next[0] <= 5000 {
		t.Fatalf("defectors should grow over naive cooperators: %v", next)
	}
}

func TestReplicatorConservesAndConverges(t *testing.T) {
	for _, season := range Seasons() {
		strats := buildClassics(t)
		m := Matrix(strats, season.Params)
		shares := Evenly(len(strats))
		for i := 0; i < 60; i++ {
			shares = Replicate(shares, m)
			shares, _ = Prune(shares, 100)
			if sum(shares) != ShareScale {
				t.Fatalf("%s epoch %d: total %d", season.Name, i, sum(shares))
			}
		}
	}
}

func TestReplicateZeroPayoffKeepsShares(t *testing.T) {
	m := [][]int{{0, 0}, {0, 0}}
	out := Replicate([]int{6000, 4000}, m)
	if out[0] != 6000 || out[1] != 4000 {
		t.Fatalf("expected unchanged shares, got %v", out)
	}
}

func TestPrune(t *testing.T) {
	shares := []int{5000, 4950, 50}
	out, dead := Prune(shares, 100)
	if !dead[2] || dead[0] || dead[1] {
		t.Fatalf("wrong extinction flags %v", dead)
	}
	if out[2] != 0 || sum(out) != ShareScale {
		t.Fatalf("bad pruned shares %v", out)
	}
	out2, dead2 := Prune([]int{40, 30, 30}, 100)
	if sum(out2) != ShareScale {
		t.Fatalf("fallback should still sum: %v", out2)
	}
	alive := 0
	for _, d := range dead2 {
		if !d {
			alive++
		}
	}
	if alive != 1 {
		t.Fatalf("exactly one survivor expected, got %d", alive)
	}
}

func TestSeedAndWithout(t *testing.T) {
	out := Seed([]int{6000, 4000}, 500)
	if len(out) != 3 || out[2] != 500 || sum(out) != ShareScale {
		t.Fatalf("bad seed %v", out)
	}
	if out[0] != 5700 || out[1] != 3800 {
		t.Fatalf("seed should shrink proportionally: %v", out)
	}
	if got := Seed(nil, 500); len(got) != 1 || got[0] != ShareScale {
		t.Fatalf("first entrant should own the dish: %v", got)
	}
	w := Without([]int{5000, 3000, 2000}, 0)
	if len(w) != 2 || w[0] != 6000 || w[1] != 4000 {
		t.Fatalf("bad without %v", w)
	}
}

func TestMutate(t *testing.T) {
	tft := mustParse(t, "C01D01")
	m, err := Mutate(tft, 1, "C", -1, -1)
	if err != nil || Encode(m) != "C01C01" {
		t.Fatalf("mutate action: %v %q", err, Encode(m))
	}
	m, err = Mutate(tft, 0, "", 1, -1)
	if err != nil || Encode(m) != "C11D01" {
		t.Fatalf("mutate next: %v %q", err, Encode(m))
	}
	if _, err = Mutate(tft, 2, "", -1, -1); err == nil {
		t.Fatalf("state out of range must fail")
	}
	if _, err = Mutate(tft, 0, "", 2, -1); err == nil {
		t.Fatalf("next out of range must fail")
	}
	if _, err = Mutate(tft, 0, "X", -1, -1); err == nil {
		t.Fatalf("bad action must fail")
	}
}

func TestSeasonsAreValidDilemmas(t *testing.T) {
	for _, s := range Seasons() {
		if err := s.Params.Validate(); err != nil {
			t.Fatalf("%s: %v", s.Name, err)
		}
	}
	if SeasonFor(1).Name != "Classic" || SeasonFor(5).Name != "Classic" || SeasonFor(2).Name != "Last Call" {
		t.Fatalf("season rotation is wrong")
	}
}

func TestParamsValidate(t *testing.T) {
	bad := []Params{
		{T: 3, R: 5, P: 1, S: 0, Rounds: 10},
		{T: 5, R: 3, P: 3, S: 0, Rounds: 10},
		{T: 6, R: 3, P: 1, S: 0, Rounds: 10},
		{T: 5, R: 3, P: 1, S: 0, Rounds: 0},
		{T: 5, R: 3, P: 1, S: 0, Rounds: 501},
	}
	for _, p := range bad {
		if p.Validate() == nil {
			t.Fatalf("expected invalid: %+v", p)
		}
	}
}

func TestValidName(t *testing.T) {
	good := []string{"Sly Tit", "a", "Strategy-9_x"}
	for _, n := range good {
		if err := ValidName(n); err != nil {
			t.Fatalf("%q: %v", n, err)
		}
	}
	bad := []string{"", " lead", "trail ", "pipe|name", "line\nbreak", "twenty five characters long"}
	for _, n := range bad {
		if ValidName(n) == nil {
			t.Fatalf("expected invalid name %q", n)
		}
	}
}

func TestFormat(t *testing.T) {
	if Percent(1234) != "12.34%" || Percent(5) != "0.05%" || Percent(10000) != "100.00%" {
		t.Fatalf("percent formatting broken")
	}
	if Ratio2(300, 100) != "3.00" || Ratio2(99, 100) != "0.99" || Ratio2(1, 0) != "0.00" {
		t.Fatalf("ratio formatting broken")
	}
	if Bar(5000, 10) != "#####....." || Bar(1, 10) != "#........." || Bar(0, 4) != "...." {
		t.Fatalf("bar formatting broken")
	}
}

func TestChallengerPicksBestResponse(t *testing.T) {
	classic := classicParams()
	lastCall := Params{T: 5, R: 3, P: 1, S: 0, Rounds: 1}

	coop := []Strategy{mustParse(t, "C01D01"), mustParse(t, "C01D11"), mustParse(t, "C00")}
	coopShares := Evenly(3)
	candidates := []Strategy{mustParse(t, "C01D01"), mustParse(t, "D00"), mustParse(t, "C01D10")}
	if got := Challenger(coop, coopShares, candidates, lastCall); got != 1 {
		t.Fatalf("one round game should invite the defector, got %d", got)
	}

	defectors := []Strategy{mustParse(t, "D00")}
	reciprocators := []Strategy{mustParse(t, "C01D01"), mustParse(t, "C01D11"), mustParse(t, "C00")}
	if got := Challenger(defectors, []int{ShareScale}, reciprocators, classic); got != 0 {
		t.Fatalf("a tie between reciprocators should go to the first candidate, got %d", got)
	}

	if got := Challenger(coop, coopShares, nil, classic); got != -1 {
		t.Fatalf("no candidates must return -1, got %d", got)
	}
}

func TestDefectorsTakeOverOneRoundSeason(t *testing.T) {
	lastCall := Params{T: 5, R: 3, P: 1, S: 0, Rounds: 1}
	strats := buildClassics(t)
	m := Matrix(strats, lastCall)
	shares := Evenly(len(strats))
	for i := 0; i < 40; i++ {
		shares = Replicate(shares, m)
	}
	if shares[0] < 9900 {
		t.Fatalf("always defect should own the dish in a one round season: %v", shares)
	}
}

func TestReciprocatorsRetakeDefectorWorld(t *testing.T) {
	classic := classicParams()
	strats := []Strategy{mustParse(t, "D00"), mustParse(t, "C01D01")}
	m := Matrix(strats, classic)
	shares := []int{9500, 500}
	for i := 0; i < 30; i++ {
		shares = Replicate(shares, m)
	}
	if shares[1] < 9900 {
		t.Fatalf("a small tit for tat colony should take over a defector world: %v", shares)
	}
}
