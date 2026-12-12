// Package hashchain is the second user of claimcheck
// (gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck), unrelated to the ecology: claims that
// sha256 applied Steps times to sha256(seed) gives a final hash. The machine
// is three lines; posting, challenging and the bonds are the package's.
package hashchain

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"

	"gno.land/p/g15qcyfz07jss545g4ekjss8v6r7q4ptc6jgav5c/claimcheck"
)

// MinBond is 0.1 GNOT (testnet); Window is 300 blocks; one challenge re-runs at most 1,000 hashes.
const (
	MinBond = 100000
	Window  = 300
)

var book = claimcheck.NewBook(MinBond, Window, 1000, 1025)

// iter is the machine: step i hashes the state.
type iter struct{}

func (iter) Step(i int, s []byte) []byte { h := sha256.Sum256(s); return h[:] }

// Post claims that steps hashes from sha256(seed) end in final, with a
// checkpoint every every hashes (leaves: hex, comma-separated).
func Post(cur realm, seed string, steps, every int, final, leaves string) int {
	if !cur.Previous().IsUserCall() {
		panic("hashchain: post from a user account")
	}
	f, err := hex.DecodeString(final)
	if err != nil {
		panic("hashchain: final is not hex")
	}
	start := sha256.Sum256([]byte(seed))
	return book.Post(claimcheck.Post{Topic: "sha256/" + hex.EncodeToString(start[:8]), Poster: cur.Previous().Address(),
		Bond: unsafe.OriginSend().AmountOf("ugnot"), Height: runtime.ChainHeight(), Start: start[:], Final: f,
		Steps: steps, Every: every, Leaves: claimcheck.Hexes(leaves), Parent: -1})
}

// Check challenges interval c of claim id (as checked/ecology's Check).
func Check(cur realm, id, c int, state, proof, next, nextProof string) string {
	s, _ := hex.DecodeString(state)
	v := book.Check(id, c, s, claimcheck.Hexes(proof), claimcheck.Hexes(next)[0], claimcheck.Hexes(nextProof), iter{}, runtime.ChainHeight(), cur.Previous().Address())
	if v.Struck {
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), v.To, chain.NewCoins(chain.NewCoin("ugnot", v.Payout)))
		return "struck"
	}
	if v.Late {
		return "late"
	}
	return "agreed"
}

// Release returns claim id's bond to its poster once its window has passed.
func Release(cur realm, id int) {
	to, amt := book.Release(id, runtime.ChainHeight())
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amt)))
}

// ClaimJSON returns claim id with its status.
func ClaimJSON(id int) string { return book.JSON(id, runtime.ChainHeight()) }

// Render shows the number of claims.
func Render(string) string {
	return "# Hash chains\n\nClaims about iterated sha256, checked by claimcheck on challenge: " + itoa(book.Len()) + " so far. See ClaimJSON(id).\n"
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	s := ""
	for ; n > 0; n /= 10 {
		s = string(rune('0'+n%10)) + s
	}
	return s
}
