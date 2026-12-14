package review

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestParseVerdict(t *testing.T) {
	for _, s := range []string{"clear", " Clear ", "concerns", "invalid", "uphold", "dismiss"} {
		v, err := ParseVerdict(s)
		urequire.NoError(t, err)
		uassert.True(t, v != NoVerdict, s)
	}
	_, err := ParseVerdict("none")
	uassert.Error(t, err)
	_, err = ParseVerdict("lgtm")
	uassert.Error(t, err)
	uassert.True(t, Clear.IsReviewVerdict())
	uassert.False(t, Clear.IsJuryVerdict())
	uassert.True(t, Dismiss.IsJuryVerdict())
}

func TestChecksMatchOfficialGuide(t *testing.T) {
	uassert.Equal(t, 16, NumChecks)
	official := 0
	for _, c := range Checks {
		if c.Source == "gno-ai-contract-review" {
			official++
		}
	}
	// docs/resources/gno-ai-contract-review.md lists 13 review items.
	uassert.Equal(t, 13, official)
}

func TestValidateChecklist(t *testing.T) {
	all := "yyyyyyyyyyyyyyyy"
	uassert.NoError(t, ValidateChecklist(Clear, all))
	uassert.NoError(t, ValidateChecklist(Clear, "yyy-yyyyyyyyyyyy"))
	uassert.Error(t, ValidateChecklist(Clear, "yyyyyyynyyyyyyyy"))
	uassert.Error(t, ValidateChecklist(Clear, "-yyyyyyyyyyyyyyy"), "clear needs not-private confirmed")
	uassert.Error(t, ValidateChecklist(Concerns, all))
	uassert.NoError(t, ValidateChecklist(Concerns, "yyyyyyynyyyyyyyy"))
	uassert.NoError(t, ValidateChecklist(Invalid, "----------------"))
	uassert.Error(t, ValidateChecklist(Clear, "yyy"))
	uassert.Error(t, ValidateChecklist(Clear, "yyyyyyyyyyyyyyyx"))
	uassert.Error(t, ValidateChecklist(Uphold, all))
}

func TestCommitsBindEveryField(t *testing.T) {
	a := testutils.TestAddress("alice")
	b := testutils.TestAddress("bob")
	h := "0000000000000000000000000000000000000000000000000000000000000000"
	base := ReviewCommit(1, a, Clear, h, "yyyyyyyyyyyyyyyy", "salt-salt-salt-salt")
	uassert.Equal(t, 64, len(base))
	uassert.Equal(t, base, ReviewCommit(1, a, Clear, h, "yyyyyyyyyyyyyyyy", "salt-salt-salt-salt"))
	others := []string{
		ReviewCommit(2, a, Clear, h, "yyyyyyyyyyyyyyyy", "salt-salt-salt-salt"),
		ReviewCommit(1, b, Clear, h, "yyyyyyyyyyyyyyyy", "salt-salt-salt-salt"),
		ReviewCommit(1, a, Concerns, h, "yyyyyyyyyyyyyyyy", "salt-salt-salt-salt"),
		ReviewCommit(1, a, Clear, "1"+h[1:], "yyyyyyyyyyyyyyyy", "salt-salt-salt-salt"),
		ReviewCommit(1, a, Clear, h, "yyyyyyyyyyyyyyy-", "salt-salt-salt-salt"),
		ReviewCommit(1, a, Clear, h, "yyyyyyyyyyyyyyyy", "salt-salt-salt-salT"),
		JuryCommit(1, a, Clear, "salt-salt-salt-salt"),
	}
	for _, o := range others {
		uassert.NotEqual(t, base, o)
	}
	uassert.NotEqual(t, JuryCommit(1, a, Uphold, "salt-salt-salt-salt"), JuryCommit(1, a, Dismiss, "salt-salt-salt-salt"))
}

func TestReviewCommitVector(t *testing.T) {
	// Pinned vector: off-chain tools (cmd/readfirst) must produce the same hash.
	a := address("g1v9kxjcm9ta047h6lta047h6lta047h6lzd40gh")
	got := ReviewCommit(7, a, Clear, "ab00000000000000000000000000000000000000000000000000000000000000", "yyyyyyyyyyyyyyyy", "0123456789abcdef")
	uassert.Equal(t, "88cd959e602806a52ffa7521359930dfe947a5b1b9ba2868358932b265df4227", got)
}

func TestValidateSaltAndCodeHash(t *testing.T) {
	uassert.Error(t, ValidateSalt("short"))
	uassert.NoError(t, ValidateSalt("0123456789abcdef"))
	uassert.Error(t, ValidateSalt("0123456789abcdef\x1f"))
	uassert.NoError(t, ValidateCodeHash("ab00000000000000000000000000000000000000000000000000000000000000"))
	uassert.Error(t, ValidateCodeHash("AB00000000000000000000000000000000000000000000000000000000000000"))
	uassert.Error(t, ValidateCodeHash("ab"))
}

func TestDraw(t *testing.T) {
	var cands []address
	for _, n := range []string{"a", "b", "c", "d", "e", "f", "g"} {
		cands = append(cands, testutils.TestAddress(n))
	}
	got := Draw(cands, 3, []byte("seed"))
	uassert.Equal(t, 3, len(got))
	uassert.True(t, got[0] != got[1] && got[1] != got[2] && got[0] != got[2], "seats must be distinct")
	again := Draw(cands, 3, []byte("seed"))
	for i := range got {
		uassert.Equal(t, got[i], again[i], "same seed, same draw")
	}
	uassert.Equal(t, testutils.TestAddress("a"), cands[0], "input untouched")
	uassert.True(t, Draw(cands[:2], 3, []byte("seed")) == nil)

	// Every candidate gets drawn across seeds (no candidate is unreachable).
	seen := map[address]bool{}
	for i := 0; i < 60; i++ {
		for _, a := range Draw(cands, 1, []byte{byte(i)}) {
			seen[a] = true
		}
	}
	uassert.Equal(t, len(cands), len(seen))
}

func TestTally(t *testing.T) {
	h1 := "11"
	h2 := "22"
	v, ok := Tally([]Vote{{Clear, h1}, {Clear, h1}, {Concerns, h1}}, 2)
	uassert.True(t, ok)
	uassert.True(t, v.Verdict == Clear)
	uassert.Equal(t, h1, v.CodeHash)

	// Same verdict on different code is not agreement.
	_, ok = Tally([]Vote{{Clear, h1}, {Clear, h2}, {Concerns, h1}}, 2)
	uassert.False(t, ok)

	_, ok = Tally([]Vote{{Uphold, ""}}, 2)
	uassert.False(t, ok)
	v, ok = Tally([]Vote{{Dismiss, ""}, {Uphold, ""}, {Uphold, ""}}, 2)
	uassert.True(t, ok)
	uassert.True(t, v.Verdict == Uphold)
}

func TestPaths(t *testing.T) {
	e, err := TrustedEntry("gno.land/r/nym-alice123/app/v0")
	urequire.NoError(t, err)
	uassert.Equal(t, "nym-alice123/app/v0", e)
	e, err = TrustedEntry("gno.land/p/g1abc/lib")
	urequire.NoError(t, err)
	uassert.Equal(t, "g1abc/lib", e)
	uassert.Equal(t, "nym-alice123", Namespace("gno.land/r/nym-alice123/app/v0"))

	for _, bad := range []string{"", "gno.land/r/", "gno.land/r/alice", "gno.land/x/alice/app", "example.com/r/a/b",
		"gno.land/r/Alice/app", "gno.land/r/alice//app", "gno.land/r/alice/../app", "gno.land/r/alice/app/", "gno.land/r/alice/app.v2"} {
		uassert.Error(t, ValidatePkgPath(bad), bad)
	}
}

func TestBPS(t *testing.T) {
	uassert.Equal(t, int64(500), BPS(10000, 500))
	uassert.Equal(t, int64(0), BPS(19, 500))
	uassert.Equal(t, int64(4611686018427387), BPS(9223372036854775807, 5), "no overflow on large amounts")
}
