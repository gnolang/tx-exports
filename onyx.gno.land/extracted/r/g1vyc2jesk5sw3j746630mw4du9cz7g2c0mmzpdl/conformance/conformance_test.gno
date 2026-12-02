package conformance

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	hashA = strings.Repeat("a", 64)
	hashB = strings.Repeat("b", 64)
	hashC = strings.Repeat("c", 64)
)

func TestRegisterAndQuery(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	RegisterSet(cross(cur), "tm2-tx-v1", hashA, 45, "github.com/gnolang/gno@v1.8.0", "https://github.com/zachsplat/tm2-conformance")
	AddGroup(cross(cur), "tm2-tx-v1", "call", hashB, 13)

	name, ok := IsRegistered(hashA)
	uassert.True(t, ok)
	uassert.Equal(t, "tm2-tx-v1", name)
	_, ok = IsRegistered(hashC)
	uassert.False(t, ok)

	s, ok := GetSet("tm2-tx-v1")
	uassert.True(t, ok)
	uassert.Equal(t, 45, s.Vectors)
	uassert.Equal(t, 1, len(s.Groups))
	uassert.Equal(t, "call", s.Groups[0].Name)

	// A copy: changing it leaves the registry alone.
	s.Groups[0].Name = "changed"
	s2, _ := GetSet("tm2-tx-v1")
	uassert.Equal(t, "call", s2.Groups[0].Name)
}

func TestOnlyOwnerRegisters(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, "only the owner can register a vector set", func() {
		RegisterSet(cross(cur), "other", hashC, 1, "x", "y")
	})
	uassert.AbortsWithMessage(t, cur, "only the owner can add a group", func() {
		AddGroup(cross(cur), "tm2-tx-v1", "memo", hashC, 5)
	})
}

func TestRegisterRules(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	uassert.AbortsWithMessage(t, cur, "set tm2-tx-v1 is already registered", func() {
		RegisterSet(cross(cur), "tm2-tx-v1", hashC, 1, "x", "y")
	})
	uassert.AbortsWithMessage(t, cur, "a set with this hash is already registered", func() {
		RegisterSet(cross(cur), "renamed", hashA, 1, "x", "y")
	})
	uassert.AbortsWithMessage(t, cur, "hash must be 64 lower-case hex characters", func() {
		RegisterSet(cross(cur), "bad-hash", strings.Repeat("A", 64), 1, "x", "y")
	})
	uassert.AbortsWithMessage(t, cur, "name may hold only a-z, 0-9, '-', '_' and '.'", func() {
		RegisterSet(cross(cur), "Bad Name", hashC, 1, "x", "y")
	})
	uassert.AbortsWithMessage(t, cur, "groups would hold 46 vectors, the set has 45", func() {
		AddGroup(cross(cur), "tm2-tx-v1", "too-big", hashC, 33)
	})
	uassert.AbortsWithMessage(t, cur, "group call is already registered", func() {
		AddGroup(cross(cur), "tm2-tx-v1", "call", hashC, 1)
	})
}

func TestSubmitResult(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	SubmitResult(cross(cur), "tm2-tx-v1", "@gnolang/gno-js-client 4.0.0", "sign", 44, 1, 0, 0, hashB)

	uassert.AbortsWithMessage(t, cur, "counts add up to 44, the set has 45 vectors", func() {
		SubmitResult(cross(cur), "tm2-tx-v1", "x", "sign", 44, 0, 0, 0, hashB)
	})
	uassert.AbortsWithMessage(t, cur, "no set named nope", func() {
		SubmitResult(cross(cur), "nope", "x", "sign", 45, 0, 0, 0, hashB)
	})
	uassert.AbortsWithMessage(t, cur, "client must not contain | ` < > [ ] or a backslash", func() {
		SubmitResult(cross(cur), "tm2-tx-v1", "a|b", "sign", 45, 0, 0, 0, hashB)
	})
	uassert.AbortsWithMessage(t, cur, "counts must not be negative", func() {
		SubmitResult(cross(cur), "tm2-tx-v1", "x", "sign", 46, -1, 0, 0, hashB)
	})

	// Resubmitting replaces; another address adds a row.
	SubmitResult(cross(cur), "tm2-tx-v1", "@gnolang/gno-js-client 4.0.0", "sign", 45, 0, 0, 0, hashC)
	testing.SetRealm(testing.NewUserRealm(bob))
	SubmitResult(cross(cur), "tm2-tx-v1", "@gnolang/gno-js-client 4.0.0", "sign", 44, 1, 0, 0, hashB)

	rs := Results("tm2-tx-v1")
	uassert.Equal(t, 2, len(rs))
	for _, r := range rs {
		if r.By == alice {
			uassert.Equal(t, 45, r.Pass)
			uassert.Equal(t, hashC, r.ResultsSHA256)
		}
	}
}

func TestRender(cur realm, t *testing.T) {
	home := Render("")
	uassert.True(t, strings.Contains(home, "| [tm2-tx-v1]("), home)
	uassert.True(t, strings.Contains(home, "@gnolang/gno-js-client 4.0.0"), home)

	set := Render("set/tm2-tx-v1")
	uassert.True(t, strings.Contains(set, "| call | 13 | `"+hashB+"` |"), set)

	uassert.True(t, strings.Contains(Render("set/missing"), "No set named missing"))

	payload := Render("payload")
	uassert.True(t, strings.Contains(payload, `"func":"SubmitResult"`), payload)
	uassert.True(t, strings.Contains(payload, `"fee":{"amount":[{"amount":"2000000","denom":"ugnot"}],"gas":"2000000"}`), payload)
}
