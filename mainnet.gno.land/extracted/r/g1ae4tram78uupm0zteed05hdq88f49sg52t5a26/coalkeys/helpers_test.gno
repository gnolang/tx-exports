package coalkeys

import (
	"chain"
	"chain/runtime"
	"encoding/hex"
	"sort"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/sealcore"
)

const sealPath = "gno.land/r/g1ae4tram78uupm0zteed05hdq88f49sg52t5a26/coalseal"

// Test addresses with no key relation to the vectors (bech32 of "name____...").
const (
	alice   = address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	relayer = address("g1wfjkcctev4e97h6lta047h6lta047h6lyh98u9")
)

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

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

var heightModel int64

// The harness gives every Test* function a fresh context while realm state persists: carry the height.
func begin() {
	if heightModel > 0 {
		testing.SetHeight(heightModel)
	}
}

func end() { heightModel = runtime.ChainHeight() }

func as(who address) {
	testing.SetOriginCaller(who)
	testing.SetOriginSend(nil)
}

func roots(s *tsigner) (string, string) { return hx(s.rootSha), hx(s.rootKec) }

// signFor signs payload for `addr` under signer s (epoch 0) for the coalkeys realm.
func signFor(s *tsigner, addr address, leaf int, payload string) []byte {
	sha, kec := roots(s)
	return s.Sign([]byte(sealcore.AuthMessage("dev", sealPath, realmPath, addr, sha, kec, 0, leaf, payload)), leaf)
}

func entryOf(algo string, raw []byte) string {
	return algo + ":" + strconv.Itoa(len(raw)) + ":" + sha(raw) + ":" + kec(raw)
}

// rawKey is the i-th test public key: 32 bytes.
func rawKey(i int) []byte { return tsum([]byte("coalkeys test key " + strconv.Itoa(i))) }

func keyEntry(i int) string { return entryOf("ed25519", rawKey(i)) }

// joined is a batch text: the entries in ascending order.
func joined(l ...string) string {
	sort.Strings(l)
	return strings.Join(l, "\n")
}

func batchOf(from, n int) string {
	var l []string
	for i := from; i < from+n; i++ {
		l = append(l, keyEntry(i))
	}
	return joined(l...)
}

func chainCoins(denom string, amt int64) chain.Coins { return chain.Coins{{denom, amt}} }

// reversed joins two entries in descending order, which the realm must refuse.
func reversed(a, b string) string {
	if a < b {
		return b + "\n" + a
	}
	return a + "\n" + b
}
