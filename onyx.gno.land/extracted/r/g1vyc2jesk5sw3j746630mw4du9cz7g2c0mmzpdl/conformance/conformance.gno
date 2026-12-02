// Package conformance is an on-chain registry for tm2 transaction test
// vectors and for client results against them.
//
// The owner registers a vector set by its sha256 (the hash of vectors.jsonl,
// as MANIFEST.json gives it) together with the hash of each group of vectors.
// Anyone can then submit a result: which client and version they ran, how
// many vectors passed, diverged, were refused or skipped, and the sha256 of
// their results file. A result is stored under the submitter's address, so a
// reader can weigh it by who sent it, and can rerun the set to check it.
//
// Other realms and packages can call IsRegistered to check that a vector set
// hash is one this registry knows.
package conformance

import (
	"chain/runtime"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// owner is the only address that can register vector sets: the address
// that deployed this realm, whose namespace it lives in.
const owner address = "g1vyc2jesk5sw3j746630mw4du9cz7g2c0mmzpdl"

const realmPath = "gno.land/r/g1vyc2jesk5sw3j746630mw4du9cz7g2c0mmzpdl/conformance"

const (
	maxLabel = 64
	maxURL   = 200
)

// Set is a registered vector set.
type Set struct {
	Name      string
	SHA256    string // of vectors.jsonl
	Vectors   int
	Reference string // the implementation the expected outputs come from
	URL       string // where to get the set
	Height    int64  // block height of registration
	Groups    []Group
}

// Group is a named subset of a set, with its own hash.
type Group struct {
	Name    string
	Vectors int
	SHA256  string
}

// Result is one client run against a set, as submitted.
type Result struct {
	Set           string
	Client        string // e.g. "@gnolang/gno-js-client 4.0.0"
	Mode          string // which API of the client was exercised, e.g. "wallet"
	Pass          int
	Diverge       int
	Refused       int
	Skip          int
	ResultsSHA256 string // of the adapter's results file
	By            address
	Height        int64
}

var (
	sets    = avl.NewTree() // set name -> *Set
	byHash  = avl.NewTree() // sha256 -> set name
	results = avl.NewTree() // set/client/mode/submitter -> *Result
)

// RegisterSet records a vector set. A name and a hash can each be registered
// once: a changed set is a new set with a new name.
func RegisterSet(cur realm, name, sha256hex string, vectors int, reference, url string) {
	if cur.Previous().Address() != owner {
		panic("only the owner can register a vector set")
	}
	mustLabel("name", name)
	mustHash(sha256hex)
	mustText("reference", reference, maxLabel)
	mustText("url", url, maxURL)
	if vectors <= 0 {
		panic("vectors must be positive")
	}
	if sets.Has(name) {
		panic("set " + name + " is already registered")
	}
	if byHash.Has(sha256hex) {
		panic("a set with this hash is already registered")
	}
	sets.Set(name, &Set{
		Name: name, SHA256: sha256hex, Vectors: vectors,
		Reference: reference, URL: url, Height: runtime.ChainHeight(),
	})
	byHash.Set(sha256hex, name)
}

// AddGroup records the hash of one group of a registered set. The group
// counts may not add up to more than the set's vector count.
func AddGroup(cur realm, set, group, sha256hex string, vectors int) {
	if cur.Previous().Address() != owner {
		panic("only the owner can add a group")
	}
	s := mustSet(set)
	mustLabel("group", group)
	mustHash(sha256hex)
	if vectors <= 0 {
		panic("vectors must be positive")
	}
	total := vectors
	for _, g := range s.Groups {
		if g.Name == group {
			panic("group " + group + " is already registered")
		}
		total += g.Vectors
	}
	if total > s.Vectors {
		panic(ufmt.Sprintf("groups would hold %d vectors, the set has %d", total, s.Vectors))
	}
	s.Groups = append(s.Groups, Group{Name: group, Vectors: vectors, SHA256: sha256hex})
}

// SubmitResult records a client's result against a set. The four counts
// must add up to the set's vector count. A later submission from the same
// address for the same set, client and mode replaces the earlier one.
func SubmitResult(cur realm, set, client, mode string, pass, diverge, refused, skip int, resultsSHA256 string) {
	s := mustSet(set)
	mustText("client", client, maxLabel)
	mustLabel("mode", mode)
	mustHash(resultsSHA256)
	if pass < 0 || diverge < 0 || refused < 0 || skip < 0 {
		panic("counts must not be negative")
	}
	if pass+diverge+refused+skip != s.Vectors {
		panic(ufmt.Sprintf("counts add up to %d, the set has %d vectors", pass+diverge+refused+skip, s.Vectors))
	}
	by := cur.Previous().Address()
	results.Set(resultKey(set, client, mode, by), &Result{
		Set: set, Client: client, Mode: mode,
		Pass: pass, Diverge: diverge, Refused: refused, Skip: skip,
		ResultsSHA256: resultsSHA256, By: by, Height: runtime.ChainHeight(),
	})
}

// IsRegistered reports whether sha256hex is the hash of a registered set,
// and its name.
func IsRegistered(sha256hex string) (string, bool) {
	if !byHash.Has(sha256hex) {
		return "", false
	}
	return byHash.Get(sha256hex).(string), true
}

// GetSet returns a copy of a registered set.
func GetSet(name string) (Set, bool) {
	if !sets.Has(name) {
		return Set{}, false
	}
	s := *sets.Get(name).(*Set)
	s.Groups = append([]Group(nil), s.Groups...)
	return s, true
}

// Results returns copies of every result submitted for a set.
func Results(set string) []Result {
	var out []Result
	results.Iterate(set+"/", set+"0", func(_ string, v any) bool {
		out = append(out, *v.(*Result))
		return false
	})
	return out
}

func resultKey(set, client, mode string, by address) string {
	return set + "/" + client + "/" + mode + "/" + by.String()
}

func mustSet(name string) *Set {
	if !sets.Has(name) {
		panic("no set named " + name)
	}
	return sets.Get(name).(*Set)
}

// mustLabel accepts short names made of lower-case letters, digits, '-',
// '_' and '.'. Set names, group names and modes are labels.
func mustLabel(field, s string) {
	if s == "" || len(s) > maxLabel {
		panic(field + " must be 1 to 64 characters")
	}
	for _, c := range s {
		switch {
		case c >= 'a' && c <= 'z', c >= '0' && c <= '9', c == '-', c == '_', c == '.':
		default:
			panic(field + " may hold only a-z, 0-9, '-', '_' and '.'")
		}
	}
}

// mustText accepts printable ASCII without the characters that would break
// the Markdown tables Render writes.
func mustText(field, s string, max int) {
	if len(s) > max {
		panic(ufmt.Sprintf("%s must be at most %d characters", field, max))
	}
	if strings.ContainsAny(s, "|`<>[]\\") {
		panic(field + " must not contain | ` < > [ ] or a backslash")
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] > 0x7e {
			panic(field + " must be printable ASCII")
		}
	}
}

func mustHash(h string) {
	if len(h) != 64 {
		panic("hash must be 64 lower-case hex characters")
	}
	for _, c := range h {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic("hash must be 64 lower-case hex characters")
		}
	}
}
