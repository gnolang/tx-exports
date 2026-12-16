package riverwatch

import (
	"testing"
	"time"

	"gno.land/r/g188r9satdtuxv3e80s388nl8qkrtuarc78p23m9/almanac"
)

// Pinned to the unmodified HTTP body verified by scripts/vm-proof.py.
const wsvDigest = "e3267c425566c6b422f0135a84f818be054c0999ea5dca6fc3ae09e75b820115"
const prevT = int64(1797303600)
const prevCM = int64(214)
const sampleT = int64(1797304500)
const sampleCM = int64(214)

func TestWSVBytesLifecycle(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SkipHeights((prevT - time.Now().Unix() + 4) / 5)
	almanac.Post(cross(cur), prevT, prevCM, wsvDigest)
	id := Open(cross(cur), sampleT, sampleCM)
	if almanac.RootAt(sampleT) != 0 || time.Now().Unix() >= sampleT {
		t.Fatal("sample already available at open")
	}
	testing.SkipHeights((sampleT - time.Now().Unix() + 4) / 5)
	testing.SetRealm(testing.NewUserRealm(bob))
	root := almanac.Post(cross(cur), sampleT, sampleCM, wsvDigest)
	Resolve(cross(cur), id)
	r, obs, cm, threshold, met := ReceiptOf(id)
	if r != root || obs != sampleT || cm != sampleCM || threshold != sampleCM || !met || almanac.DigestOf(r) != wsvDigest || almanac.CallerOf(r) != string(bob) {
		t.Fatal("receipt/source mismatch")
	}
	t.Log("WSV receipt: watch,root,unix,cm,threshold,met,sha256", id, r, obs, cm, threshold, met, almanac.DigestOf(r))
}
