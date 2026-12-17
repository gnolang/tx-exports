package trails

// StartElo is every bot's rating before its first match.
const StartElo = 1200

const eloK = 32

// eloExpect[i] is 1000 * the expected score of a player rated 25*i points
// above its opponent (i = 0..32), precomputed from 1/(1+10^(-d/400)).
var eloExpect = [33]int{
	500, 536, 571, 606, 640, 673, 703, 733, 760, 785,
	808, 830, 849, 867, 882, 896, 909, 920, 930, 939,
	947, 954, 960, 965, 969, 973, 977, 980, 983, 985,
	987, 989, 990,
}

func expected(diff int) int {
	neg := diff < 0
	if neg {
		diff = -diff
	}
	i := (diff + 12) / 25
	if i > 32 {
		i = 32
	}
	e := eloExpect[i]
	if neg {
		return 1000 - e
	}
	return e
}

// Elo returns new ratings after a match. score is 2 if A won, 0 if B won and
// 1 for a draw.
func Elo(ra, rb, score int) (int, int) {
	ea := expected(ra - rb)
	sa := score * 500 // 1000 = win
	delta := (eloK*(sa-ea) + sign(sa-ea)*500) / 1000
	return ra + delta, rb - delta
}

func sign(x int) int {
	if x < 0 {
		return -1
	}
	return 1
}
