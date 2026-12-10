package sealed2

// Score returns a 5-char pattern for guess vs answer:
// G = right letter right place, Y = right letter wrong place, . = absent.
func Score(guess, answer string) string {
	if len(guess) != len(answer) {
		panic("length mismatch")
	}
	n := len(answer)
	res := make([]byte, n)
	used := make([]bool, n)
	for i := 0; i < n; i++ {
		res[i] = '.'
		if guess[i] == answer[i] {
			res[i] = 'G'
			used[i] = true
		}
	}
	for i := 0; i < n; i++ {
		if res[i] == 'G' {
			continue
		}
		for j := 0; j < n; j++ {
			if !used[j] && guess[i] == answer[j] {
				res[i] = 'Y'
				used[j] = true
				break
			}
		}
	}
	return string(res)
}
