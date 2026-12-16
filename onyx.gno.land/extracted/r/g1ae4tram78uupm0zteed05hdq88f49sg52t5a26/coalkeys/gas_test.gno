package coalkeys

import (
	"testing"

	"gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"
)

// The Gas tests make one call each; their signatures are made in TestGas00Prepare so that `gno test -v`
// shows the gas of the call alone (it prints one GAS line per test function).
var (
	sgG    = newSigner("keys-gas", 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19)
	gasAcc = tvAtkAddr
	gasP   [4][]byte
	gasE   [3]string
)

func TestGas00Prepare(cur realm, t *testing.T) {
	begin()
	defer end()
	as(gasAcc)
	testing.SetRealm(testing.NewUserRealm(gasAcc))
	a, b := roots(sgG)
	coalseal.SealWithKey(cross(cur), a, b)
	testing.SkipHeights(40)
	gasE = [3]string{batchOf(5000, 1), batchOf(5100, 64), batchOf(5200, 128)}
	for j := 0; j < 3; j++ {
		gasP[j] = signFor(sgG, gasAcc, j, RegisterPayload(int64(j+1), gasE[j]))
	}
	gasP[3] = signFor(sgG, gasAcc, 3, revokePayload(3))
}

func TestGas01Register1(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Register(cross(cur), gasAcc, 0, gasE[0], gasP[0])
}

func TestGas02Register64(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Register(cross(cur), gasAcc, 1, gasE[1], gasP[1])
}

func TestGas03Register128(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Register(cross(cur), gasAcc, 2, gasE[2], gasP[2])
}

func TestGas04Revoke128(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	Revoke(cross(cur), gasAcc, 3, 3, gasP[3])
	if KeyCount(gasAcc) != 65 {
		t.Fatal("revoked the 128 batch")
	}
}

func TestGas05IsRegistered(t *testing.T) {
	if !IsRegistered(gasAcc, "ed25519", rawKey(5100)) || IsRegistered(gasAcc, "ed25519", rawKey(5200)) {
		t.Fatal("IsRegistered")
	}
}

// TestGas06SixteenLive fills an account to the limit of 16 live batches: the next one is refused before the
// signature (no leaf burned) and a revoke makes room.
func TestGas06SixteenLive(cur realm, t *testing.T) {
	begin()
	defer end()
	as(relayer)
	testing.SetRealm(testing.NewUserRealm(relayer))
	leaf := 4
	for len(get(gasAcc).live) < maxLive {
		n := BatchCount(gasAcc) + 1
		e := batchOf(int(n)*1000+10000, 128)
		Register(cross(cur), gasAcc, int64(leaf), e, signFor(sgG, gasAcc, leaf, RegisterPayload(n, e)))
		leaf++
	}
	n, e := BatchCount(gasAcc)+1, keyEntry(7)
	mustAbort(t, "16 live batches", func() {
		Register(cross(cur), gasAcc, int64(leaf), e, signFor(sgG, gasAcc, leaf, RegisterPayload(n, e)))
	})
	if coalseal.LeafUsed(gasAcc, int64(leaf)) || BatchCount(gasAcc) != n-1 {
		t.Fatal("a refused batch changes nothing")
	}
	Revoke(cross(cur), gasAcc, int64(leaf), 1, signFor(sgG, gasAcc, leaf, revokePayload(1)))
	leaf++
	if Register(cross(cur), gasAcc, int64(leaf), e, signFor(sgG, gasAcc, leaf, RegisterPayload(n, e))) != n || !IsRegistered(gasAcc, "ed25519", rawKey(7)) {
		t.Fatal("room after a revoke")
	}
}

// TestGas07WorstLookup is the dearest read: 16 live batches, a key in none of them.
func TestGas07WorstLookup(t *testing.T) {
	if IsRegistered(gasAcc, "ed25519", rawKey(999999)) {
		t.Fatal("not registered")
	}
	// a line must match whole: an entry with a cut algo is not a match inside a longer one
	if IsRegisteredDigest(gasAcc, "d25519", 32, hx(tsum(rawKey(7))), hx(tsum(rawKey(7)))) {
		t.Fatal("partial line")
	}
}
