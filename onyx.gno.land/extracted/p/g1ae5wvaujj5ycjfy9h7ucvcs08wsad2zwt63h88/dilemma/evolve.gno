package dilemma

const ShareScale = 10000

func distribute(w []int64, total int) []int {
	n := len(w)
	out := make([]int, n)
	if n == 0 {
		return out
	}
	var sum int64
	for _, x := range w {
		sum += x
	}
	if sum <= 0 {
		eq := make([]int64, n)
		for i := range eq {
			eq[i] = 1
		}
		return distribute(eq, total)
	}
	rem := make([]int64, n)
	used := 0
	for i, x := range w {
		num := int64(total) * x
		out[i] = int(num / sum)
		rem[i] = num % sum
		used += out[i]
	}
	for left := total - used; left > 0; left-- {
		best := -1
		for i := 0; i < n; i++ {
			if w[i] > 0 && rem[i] >= 0 && (best < 0 || rem[i] > rem[best]) {
				best = i
			}
		}
		out[best]++
		rem[best] = -1
	}
	return out
}

func Evenly(n int) []int {
	w := make([]int64, n)
	for i := range w {
		w[i] = 1
	}
	return distribute(w, ShareScale)
}

func Fitness(shares []int, m [][]int) []int {
	n := len(shares)
	out := make([]int, n)
	for i := 0; i < n; i++ {
		f := 0
		for j := 0; j < n; j++ {
			f += shares[j] * m[i][j]
		}
		out[i] = f
	}
	return out
}

func Replicate(shares []int, m [][]int) []int {
	n := len(shares)
	fit := Fitness(shares, m)
	w := make([]int64, n)
	var total int64
	for i := 0; i < n; i++ {
		w[i] = int64(shares[i]) * int64(fit[i])
		total += w[i]
	}
	if total <= 0 {
		out := make([]int, n)
		copy(out, shares)
		return out
	}
	return distribute(w, ShareScale)
}

func Prune(shares []int, threshold int) ([]int, []bool) {
	n := len(shares)
	dead := make([]bool, n)
	w := make([]int64, n)
	alive := 0
	for i, s := range shares {
		if s < threshold {
			dead[i] = true
		} else {
			w[i] = int64(s)
			alive++
		}
	}
	if alive == 0 {
		best := 0
		for i := 1; i < n; i++ {
			if shares[i] > shares[best] {
				best = i
			}
		}
		dead[best] = false
		w[best] = int64(shares[best])
		alive = 1
	}
	if alive == n {
		out := make([]int, n)
		copy(out, shares)
		return out, dead
	}
	return distribute(w, ShareScale), dead
}

func Without(shares []int, k int) []int {
	w := make([]int64, 0, len(shares)-1)
	for i, s := range shares {
		if i != k {
			w = append(w, int64(s))
		}
	}
	return distribute(w, ShareScale)
}

func Seed(shares []int, entry int) []int {
	if len(shares) == 0 {
		return []int{ShareScale}
	}
	w := make([]int64, len(shares))
	for i, s := range shares {
		w[i] = int64(s)
	}
	out := distribute(w, ShareScale-entry)
	return append(out, entry)
}

func Leader(shares []int) int {
	best := 0
	for i := 1; i < len(shares); i++ {
		if shares[i] > shares[best] {
			best = i
		}
	}
	return best
}

func Challenger(strats []Strategy, shares []int, candidates []Strategy, p Params) int {
	best := -1
	bestScore := -1
	for c := 0; c < len(candidates); c++ {
		score := 0
		for j := 0; j < len(strats); j++ {
			own, _ := Play(candidates[c], strats[j], p)
			score += shares[j] * own
		}
		if score > bestScore {
			best = c
			bestScore = score
		}
	}
	return best
}
