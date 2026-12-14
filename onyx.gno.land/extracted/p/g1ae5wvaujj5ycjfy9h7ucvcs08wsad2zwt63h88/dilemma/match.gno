package dilemma

import "errors"

const maxJoint = MaxStates * MaxStates

type Params struct {
	T      int
	R      int
	P      int
	S      int
	Rounds int
}

func (p Params) Validate() error {
	if !(p.T > p.R && p.R > p.P && p.P > p.S && p.S >= 0) {
		return errors.New("payoffs must satisfy T > R > P > S >= 0")
	}
	if 2*p.R <= p.T+p.S {
		return errors.New("payoffs must satisfy 2R > T + S")
	}
	if p.T > 20 {
		return errors.New("T is capped at 20")
	}
	if p.Rounds < 1 || p.Rounds > 500 {
		return errors.New("rounds must be between 1 and 500")
	}
	return nil
}

func roundPayoff(a, b int, p Params) (int, int) {
	if a == Cooperate && b == Cooperate {
		return p.R, p.R
	}
	if a == Cooperate && b == Defect {
		return p.S, p.T
	}
	if a == Defect && b == Cooperate {
		return p.T, p.S
	}
	return p.P, p.P
}

func Play(a, b Strategy, p Params) (int, int) {
	var seen [maxJoint]int
	var cumA, cumB [maxJoint + 2]int
	sa, sb := 0, 0
	for step := 0; step < p.Rounds; step++ {
		key := sa*MaxStates + sb
		if seen[key] != 0 {
			start := seen[key] - 1
			period := step - start
			remaining := p.Rounds - step
			full := remaining / period
			rest := remaining % period
			scoreA := cumA[step] + full*(cumA[step]-cumA[start]) + (cumA[start+rest] - cumA[start])
			scoreB := cumB[step] + full*(cumB[step]-cumB[start]) + (cumB[start+rest] - cumB[start])
			return scoreA, scoreB
		}
		seen[key] = step + 1
		ma, mb := a.Act[sa], b.Act[sb]
		ra, rb := roundPayoff(ma, mb, p)
		cumA[step+1] = cumA[step] + ra
		cumB[step+1] = cumB[step] + rb
		sa, sb = a.Next[sa][mb], b.Next[sb][ma]
	}
	return cumA[p.Rounds], cumB[p.Rounds]
}

func Matrix(strats []Strategy, p Params) [][]int {
	n := len(strats)
	m := make([][]int, n)
	for i := 0; i < n; i++ {
		m[i] = make([]int, n)
	}
	for i := 0; i < n; i++ {
		for j := i; j < n; j++ {
			pi, pj := Play(strats[i], strats[j], p)
			m[i][j] = pi
			m[j][i] = pj
		}
	}
	return m
}

func Extend(m [][]int, strats []Strategy, p Params) [][]int {
	n := len(strats)
	out := make([][]int, n)
	for i := 0; i < n-1; i++ {
		row := make([]int, n)
		copy(row, m[i])
		out[i] = row
	}
	out[n-1] = make([]int, n)
	last := strats[n-1]
	for i := 0; i < n; i++ {
		pl, pi := Play(last, strats[i], p)
		out[n-1][i] = pl
		if i < n-1 {
			out[i][n-1] = pi
		}
	}
	return out
}

func DropRow(m [][]int, k int) [][]int {
	n := len(m)
	out := make([][]int, 0, n-1)
	for i := 0; i < n; i++ {
		if i == k {
			continue
		}
		row := make([]int, 0, n-1)
		for j := 0; j < n; j++ {
			if j == k {
				continue
			}
			row = append(row, m[i][j])
		}
		out = append(out, row)
	}
	return out
}

type Season struct {
	Name   string
	Params Params
}

func Seasons() []Season {
	return []Season{
		{"Classic", Params{T: 5, R: 3, P: 1, S: 0, Rounds: 100}},
		{"Last Call", Params{T: 5, R: 3, P: 1, S: 0, Rounds: 1}},
		{"Gold Rush", Params{T: 9, R: 5, P: 1, S: 0, Rounds: 60}},
		{"Mercy", Params{T: 5, R: 4, P: 2, S: 1, Rounds: 150}},
	}
}

func SeasonFor(number int) Season {
	all := Seasons()
	if number < 1 {
		number = 1
	}
	return all[(number-1)%len(all)]
}
