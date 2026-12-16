package samego

import (
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

// The Gno essentials: what a Go developer (or an AI agent writing Gno) needs
// that Go doesn't have. The first ones run here on every page view; the rest
// are rules, each checked where it says.

type live struct {
	what string
	code string // the code that runs, shown on the page
	run  func() string
}

var lives = []live{
	{
		what: "There's no fmt. ufmt (gno.land/p/nt/ufmt/v0) formats with the usual verbs",
		code: `ufmt.Sprintf("%d of %s, %v", 3, "go", true)`,
		run:  func() string { return ufmt.Sprintf("%d of %s, %v", 3, "go", true) },
	},
	{
		what: "avl.Tree (gno.land/p/nt/avl/v0) keeps string keys sorted, whatever order you set them in",
		code: `t.Set("c", 1); t.Set("a", 2); t.Set("b", 3); t.Iterate("", "", collect)`,
		run: func() string {
			var t avl.Tree
			t.Set("c", 1)
			t.Set("a", 2)
			t.Set("b", 3)
			var keys []string
			t.Iterate("", "", func(k string, _ any) bool {
				keys = append(keys, k)
				return false
			})
			return strings.Join(keys, " ")
		},
	},
	{
		what: "avl.Tree.Get returns one value, not two: nil when the key is missing. Check with Has",
		code: `t.Get("missing") == nil, t.Has("missing")`,
		run: func() string {
			var t avl.Tree
			t.Set("a", 1)
			return strconv.FormatBool(t.Get("missing") == nil) + ", " + strconv.FormatBool(t.Has("missing"))
		},
	},
	{
		what: "avl.Tree.Iterate stops when the callback returns true (the opposite of a Go range-func's yield)",
		code: `t.Iterate("", "", func(k string, v any) bool { n++; return true })`,
		run: func() string {
			var t avl.Tree
			t.Set("a", 1)
			t.Set("b", 2)
			t.Set("c", 3)
			n := 0
			t.Iterate("", "", func(string, any) bool {
				n++
				return true
			})
			return "callback ran " + strconv.Itoa(n) + " time"
		},
	},
	{
		what: "avl.Tree.Set says whether the key was already there",
		code: `t.Set("a", 1), t.Set("a", 2)`,
		run: func() string {
			var t avl.Tree
			first := t.Set("a", 1)
			second := t.Set("a", 2)
			return strconv.FormatBool(first) + ", " + strconv.FormatBool(second)
		},
	},
}

// rule is a Gno fact a Go developer can't guess, with where it is checked.
type rule struct {
	topic, text, checked string
}

var rules = []rule{
	{"Files", "A package is a folder of .gno files plus gnomod.toml with two lines: module = \"gno.land/p/<you>/<name>\" and gno = \"0.9\". gno.land/p/... is a pure package; gno.land/r/... is a realm.",
		"this realm's own gnomod.toml"},
	{"State", "A realm's package-level variables are saved on chain after every transaction and are there in the next one. A pure package (gno.land/p/...) can't keep state between transactions.",
		"the Visit and Write rows above, on chain"},
	{"Library paths", "Gno's own libraries live on chain and end in /v0 at v1.9.0: gno.land/p/nt/avl/v0, gno.land/p/nt/ufmt/v0, gno.land/p/nt/uassert/v0, gno.land/p/nt/urequire/v0, gno.land/p/nt/seqid/v0, gno.land/p/nt/ownable/v0, gno.land/p/onbloc/json/v0, gno.land/p/onbloc/uint256/v0.",
		"essentials_test.gno imports every one of them"},
	{"Old API", "There is no std package any more. Code that calls std.PrevRealm(), std.GetOrigCaller() or std.GetHeight() is from older Gno: use cur.Previous(), unsafe.OriginCaller() (import \"chain/runtime/unsafe\") and runtime.ChainHeight() (import \"chain/runtime\").",
		"tx.gno compiles against chain/runtime and chain/runtime/unsafe"},
	{"Crossing functions", "A realm function that changes state takes cur realm first: func Add(cur realm, n int). Another realm calls it as pkg.Add(cross(cur), 5). Inside, cur.Previous().Address() is the caller.",
		"the relay realm, on chain"},
	{"The name cur", "cur is reserved for the first parameter of a crossing function, func F(cur realm). A local variable or any other parameter named cur doesn't compile: gno lint says `cur` is a contextual keyword.",
		"the won't-compile table on the main page (cur-variable)"},
	{"Addresses", "address is a built-in type: address(\"g1...\"), a.String(), a.IsValid(). chain.PackageAddress(path) (import \"chain\") gives a package's address. The chain package has no EncodeBech32, RawAddressSize or AddressFromRaw.",
		"the relay filetest uses chain.PackageAddress"},
	{"Getting approved", "A new package stays inert until the network's approval oracle enables it (check with vm/qpkgmeta_json). In our probes on Onyx (15 Dec 2026), a function literal whose named result is set by a deferred recover never got a verdict, and the same code as a named function was enabled within a minute. A group of snippets that declared types inside function literals also stayed queued until the types moved to package level. A byte-identical resubmission is not looked at again.",
		"this realm's own snippets/gen.py refuses both shapes; the probe packages under probe/ on Onyx"},
	{"Rejecting a call", "To reject a call, panic: a panic aborts the whole transaction and undoes every write in it. Returning an error is an ordinary return, so writes made before it stay.",
		"PanicAfterWrite, on chain"},
	{"Tests", "Tests are _test.gno files using the testing package, with gno.land/p/nt/uassert/v0 for checks: uassert.Equal(t, want, got). A test may take the realm first, func TestX(cur realm, t *testing.T), and uassert.PanicsWithMessage(t, cur, msg, f) needs it. testing.SetRealm(testing.NewUserRealm(addr)) makes the next call come from addr. Filetests are *_filetest.gno files with a // Output: block.",
		"samego_test.gno, essentials_test.gno and the filetests in this realm"},
	{"Page", "func Render(path string) string returns Markdown, and gnoweb shows it as the realm's page. A path after a colon in the URL (/r/x:about) arrives as path.",
		"this page"},
}

func renderEssentials() string {
	var b strings.Builder
	b.WriteString("# Same Go: the Gno essentials\n\n")
	b.WriteString("What a Go developer needs here that Go doesn't have. The first table ran on the chain as this page loaded (" + stamp() + "); each rule below names where it is checked.\n\n")
	b.WriteString("| What to know | Code | Result, computed now |\n|---|---|---|\n")
	for _, l := range lives {
		b.WriteString("| " + l.what + " | " + cell(l.code) + " | " + cell(l.run()) + " |\n")
	}
	b.WriteString("\n| Topic | Rule | Checked by |\n|---|---|---|\n")
	for _, r := range rules {
		b.WriteString("| " + r.topic + " | " + r.text + " | " + r.checked + " |\n")
	}
	b.WriteString("\n[Back to every experiment](/r/" + realmName() + ")\n")
	return b.String()
}

func essentialsLLMs() string {
	var b strings.Builder
	b.WriteString("Gno essentials (what Go doesn't have):\n")
	for _, l := range lives {
		b.WriteString("- " + l.what + ". " + l.code + " gives " + l.run() + ".\n")
	}
	for _, r := range rules {
		b.WriteString("- " + r.topic + ": " + r.text + "\n")
	}
	return b.String()
}
