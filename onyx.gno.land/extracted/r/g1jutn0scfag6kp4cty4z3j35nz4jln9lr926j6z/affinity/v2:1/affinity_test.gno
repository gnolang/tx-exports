package affinity

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

// The write-through path with a registered v1 is a filetest
// (filetests/z_extend_filetest.gno): only there does v1 have an owner who can
// register this realm, since a package test loads v1 with no deploy
// transaction around its init.

func TestRefusesRealmCallers(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/phisher"))
	uassert.AbortsContains(t, cur, "straight from a wallet", func() { Set(cross(cur), bob, "", 50, "") })
	testing.SetRealm(testing.NewCodeRealm("gno.land/r/g1jutn0scfag6kp4cty4z3j35nz4jln9lr926j6z/affinity/phisher"))
	uassert.AbortsContains(t, cur, "straight from a wallet", func() { SetProfile(cross(cur), "go", "hi") })
}

func TestUnregisteredIsRefusedByV1(cur realm, t *testing.T) {
	testing.SetOriginCaller(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "not the registered extension", func() { Set(cross(cur), bob, "", 50, "go") })
	uassert.Equal(t, 0, Rows(), "a refused write leaves no tag behind")
}

func TestProfile(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	SetProfile(cross(cur), "climbing, go,  gno", "I like [links](javascript:alert(1)) and *stars*")
	p, ok := Reader().Profile(alice)
	uassert.True(t, ok)
	uassert.Equal(t, "climbing,go,gno", strings.Join(p.Interests, ","))

	out := Render(alice.String())
	uassert.True(t, strings.Contains(out, `\[links\]`), "the bio is escaped: "+out)
	uassert.False(t, strings.Contains(out, "](javascript"), "no live link survives")

	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "words may only use", func() { SetProfile(cross(cur), "Go!", "") })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsContains(t, cur, "bio is", func() { SetProfile(cross(cur), "", strings.Repeat("x", 281)) })

	testing.SetRealm(testing.NewUserRealm(alice))
	ClearProfile(cross(cur))
	_, ok = Reader().Profile(alice)
	uassert.False(t, ok)
}

func ExampleRender() {
	print(Render(""))
	// Output:
	// # Affinity, generation 2
	// The richer successor. Every edge you declare here is written through to generation 1, attributed to you, so everything reading generation 1 sees it at once. This realm keeps only what generation 1 lacks: tags on an edge, and a profile.
	//
	// | rows stored here | generation 1 | generation 1 rows | this realm registered there |
	// | --- | --- | --- | --- |
	// | 0 | live | 0 | no |
	//
	// ## Read it from your realm
	// ```go
	// r := affinity.Reader()      // affinity.Rich: a Reader, plus
	// r.Tags("", from, to)        // the context on an edge
	// r.Profile(addr)             // a self-description
	// ```
	// ## Take part
	// [Declare an affinity, with tags](/r/moul/affinity/v2$help&func=Set&scope=&tags=&to=&weight=50) · [Write my profile](/r/moul/affinity/v2$help&func=SetProfile&bio=&interests=) · [Propose a match](/r/moul/affinity/v2$help&func=Propose&scope=&to=)
	//
	// Look somebody up by appending `:<address>` to this page.
}
