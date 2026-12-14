package glyphvault

import (
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

// SHA-256 of the tablichka.png shipped with the site, and two made-up digests.
const (
	hashA = "82968fad3da9ef66af3b8d79fb819a5586c88f78ffb27cb880dc8f00299307ae"
	hashB = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
	hashC = "ffeeddccbbaa99887766554433221100ffeeddccbbaa99887766554433221100"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

func TestNormalizeHash(t *testing.T) {
	cases := []struct {
		in, want string
	}{
		{hashA, hashA},
		{strings.ToUpper(hashB), hashB},
		{"  " + hashC + "\n", hashC},
		{"", ""},
		{hashA[:63], ""},
		{hashA + "0", ""},
		{"g" + hashA[1:], ""},
		{"0x" + hashA[2:], ""},
	}
	for _, c := range cases {
		uassert.Equal(t, c.want, normalizeHash(c.in), "input "+c.in)
	}
}

func TestSealAndVerify(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(alice))
	testing.SetHeight(1000)

	ok, _, _, _, _ := Verify(hashA)
	uassert.False(t, ok, "not sealed yet")

	id := SealHash(cross(cur), strings.ToUpper(hashA), "  my first tablet  ")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, 1, Count())

	ok, sealer, height, unix, note := Verify(hashA)
	uassert.True(t, ok)
	uassert.Equal(t, alice.String(), sealer.String())
	uassert.Equal(t, int64(1000), height)
	uassert.True(t, unix > 0, "block time is set")
	uassert.Equal(t, "my first tablet", note)

	// Verify accepts any case and surrounding spaces.
	ok, _, _, _, _ = Verify(" " + strings.ToUpper(hashA))
	uassert.True(t, ok)
}

func TestFirstSealWins(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "already sealed", func() {
		SealHash(cross(cur), hashA, "bob tries to claim it")
	})
	_, sealer, _, _, _ := Verify(hashA)
	uassert.Equal(t, alice.String(), sealer.String(), "the first sealer stays")
}

func TestRejectsBadInput(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "64 hex", func() {
		SealHash(cross(cur), "not-a-hash", "")
	})
	uassert.AbortsContains(t, cur, "140 bytes", func() {
		SealHash(cross(cur), hashB, strings.Repeat("x", MaxNoteLen+1))
	})
	ok, _, _, _, _ := Verify(hashB)
	uassert.False(t, ok, "a refused seal leaves no trace")
}

func TestRender(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SkipHeights(5)
	SealHash(cross(cur), hashB, "**bold** [link](https://evil.example) | pipe")
	SealHash(cross(cur), hashC, "")

	home := Render("")
	uassert.True(t, strings.Contains(home, "# Glyph Vault ledger"))
	uassert.True(t, strings.Contains(home, "(3 in total)"))
	uassert.True(t, strings.Contains(home, ":seal/"+hashA))
	// Newest first.
	uassert.True(t, strings.Index(home, hashC) < strings.Index(home, hashA), "newest seal is listed first")
	// User notes cannot inject markdown or break the table.
	uassert.False(t, strings.Contains(home, "**bold**"), "markdown in notes is escaped")
	uassert.False(t, strings.Contains(home, "[link](https://evil.example)"), "links in notes are escaped")
	uassert.False(t, strings.Contains(home, " | pipe"), "pipes in notes are escaped")

	sealed := Render("seal/" + hashA)
	uassert.True(t, strings.Contains(sealed, "**Sealed.**"))
	uassert.True(t, strings.Contains(sealed, alice.String()))
	uassert.True(t, strings.Contains(sealed, "my first tablet"))

	unknown := "abababababababababababababababababababababababababababababababab"
	uassert.True(t, strings.Contains(Render("seal/"+unknown), "**Not sealed.**"))
	uassert.True(t, strings.Contains(Render("seal/"+unknown), "func=SealHash&hash="+unknown))
	uassert.True(t, strings.Contains(Render("seal/xyz"), "# Not a fingerprint"))

	byBob := Render("by/" + bob.String())
	uassert.True(t, strings.Contains(byBob, hashB))
	uassert.True(t, strings.Contains(byBob, hashC))
	uassert.False(t, strings.Contains(byBob, hashA), "alice's seal is not listed under bob")
	uassert.True(t, strings.Contains(Render("by/nope"), "# Not an address"))

	uassert.True(t, strings.Contains(Render("page/1"), hashA))
	uassert.True(t, strings.Contains(Render("page/0"), "# Not found"))
	uassert.True(t, strings.Contains(Render("whatever"), "# Not found"))
}

func TestPaging(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(bob))
	// Fill past one page: 3 seals exist from earlier tests.
	for i := 0; i < pageSize; i++ {
		h := strings.Repeat("0", 62) + hex2(i)
		SealHash(cross(cur), h, "")
	}
	uassert.Equal(t, pageSize+3, Count())
	p1 := Render("page/1")
	p2 := Render("page/2")
	uassert.True(t, strings.Contains(p1, ":page/2)"), "page 1 links to older")
	uassert.True(t, strings.Contains(p2, ":page/1)"), "page 2 links to newer")
	uassert.True(t, strings.Contains(p2, hashA), "the oldest seal is on page 2")
	uassert.False(t, strings.Contains(p1, hashA))
	uassert.True(t, strings.Contains(Render(""), "[All seals]"))
}

func hex2(i int) string {
	const digits = "0123456789abcdef"
	return string([]byte{digits[i/16], digits[i%16]})
}
