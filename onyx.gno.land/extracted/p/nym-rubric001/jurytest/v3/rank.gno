package jurytest

// Ranking cases. Jurors put 3 or 4 answers in order, best first. A vote is
// the number of one of the k! possible orderings: the orderings of the
// answers 0..k-1 listed in lexicographic order, numbered from 1 (so for 3
// answers vote 1 is 0,1,2 and vote 6 is 2,1,0).
//
// The ruling is the Borda count of the revealed votes: an answer gets k-1
// points for a first place, k-2 for a second, and so on; the answers are
// ordered by total points. If two answers have the same total the jury did
// not agree on an order and the case has no ruling (0), as for a tie in an
// ordinary case.
//
// A juror whose order equals the ruling is coherent and shares the reward. An
// order one adjacent swap away (Kendall tau distance 1) is near: no reward and
// no penalty. Anything further loses the penalty.

// Factorial returns k! for 0 <= k <= 5 (0 otherwise).
func Factorial(k int) int {
	if k < 0 || k > 5 {
		return 0
	}
	f := 1
	for i := 2; i <= k; i++ {
		f *= i
	}
	return f
}

// PermutationOf returns the ordering (answer indices, best first) that vote
// id stands for among k answers; nil if id is not in 1..k!.
func PermutationOf(k, id int) []int {
	if k < 2 || k > 5 || id < 1 || id > Factorial(k) {
		return nil
	}
	n := id - 1
	avail := make([]int, k)
	for i := range avail {
		avail[i] = i
	}
	out := make([]int, 0, k)
	for pos := 0; pos < k; pos++ {
		f := Factorial(k - 1 - pos)
		idx := n / f
		n %= f
		out = append(out, avail[idx])
		avail = append(avail[:idx], avail[idx+1:]...)
	}
	return out
}

// PermutationID is the inverse of PermutationOf: the vote number for an
// ordering of the answers 0..k-1. It returns 0 if order is not a permutation.
func PermutationID(order []int) int {
	k := len(order)
	if k < 2 || k > 5 {
		return 0
	}
	seen := make([]bool, k)
	for _, a := range order {
		if a < 0 || a >= k || seen[a] {
			return 0
		}
		seen[a] = true
	}
	avail := make([]int, k)
	for i := range avail {
		avail[i] = i
	}
	n := 0
	for pos, a := range order {
		idx := 0
		for avail[idx] != a {
			idx++
		}
		n += idx * Factorial(k-1-pos)
		avail = append(avail[:idx], avail[idx+1:]...)
	}
	return n + 1
}

// RankDistance is the number of pairs of answers that two votes put in
// opposite order (Kendall tau distance). -1 if either vote is invalid.
func RankDistance(k, a, b int) int {
	pa, pb := PermutationOf(k, a), PermutationOf(k, b)
	if pa == nil || pb == nil {
		return -1
	}
	posB := make([]int, k)
	for i, ans := range pb {
		posB[ans] = i
	}
	d := 0
	for i := 0; i < k; i++ {
		for j := i + 1; j < k; j++ {
			if posB[pa[i]] > posB[pa[j]] {
				d++
			}
		}
	}
	return d
}

// tallyRank sets the round's winner to the Borda ordering of its counted
// votes, or 0 for no votes or a tie between two answers.
func tallyRank(r *round, k int) {
	pts := make([]int, k)
	n := 0
	for _, s := range r.seats {
		if !counted(s.vote) {
			continue
		}
		p := PermutationOf(k, s.vote)
		if p == nil {
			continue
		}
		for pos, ans := range p {
			pts[ans] += k - 1 - pos
		}
		n++
	}
	r.tallied = true
	r.winner = 0
	if n == 0 {
		return
	}
	order := make([]int, k)
	for i := range order {
		order[i] = i
	}
	// insertion sort by points, best first; equal points mean no ruling
	for i := 1; i < k; i++ {
		for j := i; j > 0 && pts[order[j]] > pts[order[j-1]]; j-- {
			order[j], order[j-1] = order[j-1], order[j]
		}
	}
	for i := 1; i < k; i++ {
		if pts[order[i]] == pts[order[i-1]] {
			return
		}
	}
	r.winner = PermutationID(order)
}
