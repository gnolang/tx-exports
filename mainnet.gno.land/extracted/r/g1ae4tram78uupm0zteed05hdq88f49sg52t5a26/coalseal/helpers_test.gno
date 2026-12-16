package coalseal

import (
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/sealcore"
)

// Test addresses with no key relation to the vectors (bech32 of "name____...").
const (
	alice   = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	bob     = address("g1vfhkyh6lta047h6lta047h6lta047h6l03vdhu")
	carol   = address("g1vdshymmvta047h6lta047h6lta047h6l2asz94")
	relayer = address("g1wfjkcctev4e97h6lta047h6lta047h6lyh98u9")
	fresh   = address("g1veex2umgta047h6lta047h6lta047h6lthkk3k")
)

func abortMsg(r any) string {
	switch x := r.(type) {
	case string:
		return x
	case error:
		return x.Error()
	}
	return "?"
}

func mustAbort(t *testing.T, substr string, fn func()) {
	r := revive(fn)
	if r == nil {
		t.Fatal("expected abort containing: " + substr)
	}
	if !strings.Contains(abortMsg(r), substr) {
		t.Fatal("abort: " + abortMsg(r) + " | want: " + substr)
	}
}

func hx(b []byte) string { return hex.EncodeToString(b) }

func unhex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

func fill32(c byte) string {
	b := make([]byte, 32)
	for i := range b {
		b[i] = c
	}
	return hx(b)
}

func commitHex(addr address, shaHex, kecHex, saltHex, pubHex, chainHex string) string {
	return hx(sealcore.CommitHashXpub(addr, unhex(shaHex), unhex(kecHex), unhex(saltHex), sealcore.XpubDigest(unhex(pubHex), unhex(chainHex))))
}

func ancCommitHex(addr address, shaHex, kecHex, saltHex, kHex, cHex string) string {
	return hx(sealcore.CommitHashAncestor(addr, unhex(shaHex), unhex(kecHex), unhex(saltHex), unhex(kHex), unhex(cHex)))
}
