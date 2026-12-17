package backgammon

import "crypto/sha256"

// RollFrom turns any seed into two fair dice. It hashes the seed with
// SHA-256 and takes bytes below 252 (a multiple of 6) so each face is equally
// likely, hashing again in the rare case the bytes run out.
func RollFrom(seed []byte) (int, int) {
	h := sha256.Sum256(seed)
	var dice []int
	for len(dice) < 2 {
		for _, b := range h {
			if b < 252 {
				dice = append(dice, int(b%6)+1)
				if len(dice) == 2 {
					break
				}
			}
		}
		if len(dice) < 2 {
			h = sha256.Sum256(h[:])
		}
	}
	return dice[0], dice[1]
}
