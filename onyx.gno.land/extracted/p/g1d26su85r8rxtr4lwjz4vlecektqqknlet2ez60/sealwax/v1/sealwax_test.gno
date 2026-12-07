package sealwax

import (
	"chain/runtime"
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
	"gno.land/p/nt/urequire/v0"
)

func TestHappyPath(cur realm, t *testing.T) {
	r := mustRound(t, cur, "happy", 10, 10)
	urequire.Equal(t, PhaseCommit.String(), r.Phase().String())
	urequire.True(t, strings.HasSuffix(r.ID(), ":happy"), "id: "+r.ID())

	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r, cur, alice, seal(r, alice, "42", saltA)))
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.NoError(t, commitAs(r, cur, bob, seal(r, bob, "7", saltB)))
	uassert.Equal(t, 2, r.Size())
	uassert.True(t, r.Has(alice))
	uassert.False(t, r.Has(carol))

	// No early reveal.
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err := revealAs(r, cur, alice, "42", saltA)
	uassert.ErrorIs(t, err, ErrNotRevealPhase)

	testing.SkipHeights(10)
	urequire.Equal(t, PhaseReveal.String(), r.Phase().String())

	// No late commit.
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.ErrorIs(t, commitAs(r, cur, carol, seal(r, carol, "1", saltC)), ErrNotCommitPhase)

	testing.SetRealm(testing.NewUserRealm(alice))
	e, err := revealAs(r, cur, alice, "42", saltA)
	urequire.NoError(t, err)
	uassert.Equal(t, "42", e.Value)
	uassert.Equal(t, 1, e.Seq)
	uassert.True(t, e.Revealed)
	uassert.Equal(t, PhaseReveal.String(), r.Phase().String())

	testing.SetRealm(testing.NewUserRealm(bob))
	_, err = revealAs(r, cur, bob, "7", saltB)
	urequire.NoError(t, err)
	// Everybody revealed: closes early.
	uassert.Equal(t, PhaseClosed.String(), r.Phase().String())
	uassert.Equal(t, int64(0), r.BlocksLeft())

	opened := r.Opened()
	urequire.Equal(t, 2, len(opened))
	uassert.Equal(t, alice, opened[0].Who)
	uassert.Equal(t, bob, opened[1].Who)
	uassert.Equal(t, 0, len(r.Sealed()))
}

func TestSealIsBoundToAddress(cur realm, t *testing.T) {
	r := mustRound(t, cur, "copycat", 5, 5)
	aliceSeal := seal(r, alice, "100", saltA)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r, cur, alice, aliceSeal))
	// Mallory (bob) copies Alice's seal verbatim.
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.NoError(t, commitAs(r, cur, bob, aliceSeal))
	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err := revealAs(r, cur, alice, "100", saltA)
	urequire.NoError(t, err)
	// Bob now knows Alice's opening but cannot use it.
	testing.SetRealm(testing.NewUserRealm(bob))
	_, err = revealAs(r, cur, bob, "100", saltA)
	uassert.ErrorIs(t, err, ErrSealMismatch)
}

func TestSealIsBoundToRound(cur realm, t *testing.T) {
	r1 := mustRound(t, cur, "r1", 5, 5)
	r2 := mustRound(t, cur, "r2", 5, 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r1, cur, alice, seal(r1, alice, "x", saltA)))
	// Replay of a seal made for r1 into r2.
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r2, cur, alice, seal(r1, alice, "x", saltA)))
	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err := revealAs(r1, cur, alice, "x", saltA)
	urequire.NoError(t, err)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err = revealAs(r2, cur, alice, "x", saltA)
	uassert.ErrorIs(t, err, ErrSealMismatch)
}

func TestRevealErrors(cur realm, t *testing.T) {
	h := runtime.ChainHeight()
	r, err := newRound("errs", cur, Config{CommitEnd: h + 3, RevealEnd: h + 6, MaxValueLen: 4})
	urequire.NoError(t, err)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r, cur, alice, seal(r, alice, "abc", saltA)))
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.NoError(t, commitAs(r, cur, bob, seal(r, bob, "toolong", saltB)))
	testing.SetRealm(testing.NewUserRealm(carol))
	urequire.NoError(t, commitAs(r, cur, carol, seal(r, carol, "v", "short")))
	testing.SkipHeights(3)

	testing.SetRealm(testing.NewUserRealm(dave))
	_, err = revealAs(r, cur, dave, "abc", saltA)
	uassert.ErrorIs(t, err, ErrNoCommitment)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err = revealAs(r, cur, alice, "abd", saltA)
	uassert.ErrorIs(t, err, ErrSealMismatch)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err = revealAs(r, cur, alice, "abc", saltB)
	uassert.ErrorIs(t, err, ErrSealMismatch)
	testing.SetRealm(testing.NewUserRealm(bob))
	_, err = revealAs(r, cur, bob, "toolong", saltB)
	uassert.ErrorIs(t, err, ErrValueTooLong)
	testing.SetRealm(testing.NewUserRealm(carol))
	_, err = revealAs(r, cur, carol, "v", "short")
	uassert.ErrorIs(t, err, ErrInvalidSalt)

	testing.SetRealm(testing.NewUserRealm(alice))
	_, err = revealAs(r, cur, alice, "abc", saltA)
	urequire.NoError(t, err)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err = revealAs(r, cur, alice, "abc", saltA)
	uassert.ErrorIs(t, err, ErrAlreadyRevealed)

	// Deadline: no reveal at/after RevealEnd.
	testing.SkipHeights(3)
	uassert.Equal(t, PhaseClosed.String(), r.Phase().String())
	testing.SetRealm(testing.NewUserRealm(bob))
	_, err = revealAs(r, cur, bob, "abcd", saltB)
	uassert.ErrorIs(t, err, ErrNotRevealPhase)

	sealed := r.Sealed()
	urequire.Equal(t, 2, len(sealed))
	uassert.Equal(t, bob, sealed[0].Who)
	uassert.Equal(t, carol, sealed[1].Who)
	uassert.False(t, sealed[0].Revealed)
	uassert.Equal(t, "", sealed[0].Value)
}

func TestExactBoundaries(cur realm, t *testing.T) {
	h := runtime.ChainHeight()
	r, err := newRound("bounds", cur, Config{CommitEnd: h + 2, RevealEnd: h + 4})
	urequire.NoError(t, err)
	testing.SkipHeights(1) // h+1: last commit block
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r, cur, alice, seal(r, alice, "v", saltA)))
	testing.SkipHeights(1) // h+2 == CommitEnd: reveal starts
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.ErrorIs(t, commitAs(r, cur, bob, seal(r, bob, "v", saltB)), ErrNotCommitPhase)
	uassert.Equal(t, int64(2), r.BlocksLeft())
	testing.SkipHeights(1) // h+3: last reveal block
	uassert.Equal(t, PhaseReveal.String(), r.Phase().String())
	testing.SkipHeights(1) // h+4 == RevealEnd
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err = revealAs(r, cur, alice, "v", saltA)
	uassert.ErrorIs(t, err, ErrNotRevealPhase)
	uassert.True(t, r.IsClosed())
}

func TestDuplicateAndRecommit(cur realm, t *testing.T) {
	r := mustRound(t, cur, "dup", 5, 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r, cur, alice, seal(r, alice, "a", saltA)))
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.ErrorIs(t, commitAs(r, cur, alice, seal(r, alice, "b", saltA)), ErrAlreadyCommitted)

	h := runtime.ChainHeight()
	r2, err := newRound("recommit", cur, Config{CommitEnd: h + 5, RevealEnd: h + 10, AllowRecommit: true})
	urequire.NoError(t, err)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r2, cur, alice, seal(r2, alice, "a", saltA)))
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.NoError(t, commitAs(r2, cur, bob, seal(r2, bob, "b", saltB)))
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r2, cur, alice, seal(r2, alice, "changed", saltA)))
	uassert.Equal(t, 2, r2.Size())
	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err = revealAs(r2, cur, alice, "a", saltA)
	uassert.ErrorIs(t, err, ErrSealMismatch)
	testing.SetRealm(testing.NewUserRealm(alice))
	e, err := revealAs(r2, cur, alice, "changed", saltA)
	urequire.NoError(t, err)
	uassert.Equal(t, 1, e.Seq, "recommit keeps the original commit order")
}

func TestMaxEntries(cur realm, t *testing.T) {
	h := runtime.ChainHeight()
	r, err := newRound("full", cur, Config{CommitEnd: h + 5, RevealEnd: h + 10, MaxEntries: 2})
	urequire.NoError(t, err)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r, cur, alice, seal(r, alice, "a", saltA)))
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.NoError(t, commitAs(r, cur, bob, seal(r, bob, "b", saltB)))
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.ErrorIs(t, commitAs(r, cur, carol, seal(r, carol, "c", saltC)), ErrRoundFull)
}

func TestInvalidSeal(cur realm, t *testing.T) {
	r := mustRound(t, cur, "badseal", 5, 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.ErrorIs(t, commitAs(r, cur, alice, "abc"), ErrInvalidSeal)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.ErrorIs(t, commitAs(r, cur, alice, strings.Repeat("g", 64)), ErrInvalidSeal)
	// Uppercase hex is normalized.
	s := strings.ToUpper(seal(r, alice, "v", saltA))
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r, cur, alice, s))
	e, _ := r.Entry(alice)
	uassert.Equal(t, strings.ToLower(s), e.Commitment)
}

func TestConfigValidation(cur realm, t *testing.T) {
	h := runtime.ChainHeight()
	bad := []Config{
		{CommitEnd: h, RevealEnd: h + 5},                                 // commit already over
		{CommitEnd: h + 5, RevealEnd: h + 5},                             // empty reveal window
		{CommitEnd: h + 5, RevealEnd: h + 3},                             // reveal before commit
		{CommitEnd: h + 5, RevealEnd: h + 9, MaxEntries: -1},             // negative cap
		{CommitEnd: h + 5, RevealEnd: h + 9, MaxEntries: 1001},           // over hard cap
		{CommitEnd: h + 5, RevealEnd: h + 9, MaxValueLen: 4097},          // over hard cap
		{CommitEnd: h + 5, RevealEnd: h + 9, MaxEntries: 1, MaxValueLen: -2}, // negative
	}
	for i, cfg := range bad {
		_, err := newRound("cfg", cur, cfg)
		uassert.ErrorIs(t, err, ErrInvalidConfig, "case "+itoa(i))
	}
	for _, id := range []string{"", "UPPER", "has space", "a|b", "a:b", "a/b", strings.Repeat("x", 65)} {
		_, err := newRound(id, cur, Config{CommitEnd: h + 1, RevealEnd: h + 2})
		uassert.ErrorIs(t, err, ErrInvalidID, "id "+id)
	}
	r, err := newRound("defaults", cur, Config{CommitEnd: h + 1, RevealEnd: h + 2})
	urequire.NoError(t, err)
	uassert.Equal(t, DefaultMaxEntries, r.Config().MaxEntries)
	uassert.Equal(t, DefaultMaxValueLen, r.Config().MaxValueLen)
}

func TestNoCommitsClosesAtCommitEnd(cur realm, t *testing.T) {
	r := mustRound(t, cur, "empty", 3, 100)
	testing.SkipHeights(3)
	uassert.Equal(t, PhaseClosed.String(), r.Phase().String())
	_, err := r.Seed()
	uassert.ErrorIs(t, err, ErrNoReveals)
}

func TestNonCurrentRealmRejected(cur realm, t *testing.T) {
	// A realm value captured in an earlier frame is no longer current.
	var stale realm
	func(cur realm) { stale = cur }(cross(cur))
	_, err := NewRound(0, stale, "stale", Config{CommitEnd: runtime.ChainHeight() + 1, RevealEnd: runtime.ChainHeight() + 2})
	uassert.ErrorIs(t, err, ErrSpoofedRealm)

	r := mustRound(t, cur, "stale2", 5, 5)
	uassert.ErrorIs(t, r.Commit(0, stale, seal(r, alice, "v", saltA)), ErrSpoofedRealm)
}

func TestPreimageAndVector(cur realm, t *testing.T) {
	// Fixed test vector, shared with scripts/seal.sh and the README.
	round := "gno.land/r/demo/x:1"
	who := address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	pre := Preimage(round, who, "hello|world", "0123456789abcdef")
	uassert.Equal(t, "sealwax/v1|gno.land/r/demo/x:1|g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5|11|hello|world|0123456789abcdef", pre)
	c := Commitment(round, who, "hello|world", "0123456789abcdef")
	uassert.Equal(t, 64, len(c))
	uassert.Equal(t, "25613d1ede81233863d12574b914ec405eeb6bfc78773ca2ae6cd122255cfce9", c)
	uassert.True(t, Verify(round, who, "hello|world", "0123456789abcdef", c))
	uassert.True(t, Verify(round, who, "hello|world", "0123456789abcdef", strings.ToUpper(c)))
	uassert.False(t, Verify(round, who, "hello|world", "0123456789abcdeF", c))
	uassert.False(t, Verify(round, who, "hello|world", "short", c))
	// Length prefix keeps the encoding injective: moving the separator
	// between value and salt changes the preimage.
	uassert.NotEqual(t, Preimage(round, who, "a|bbbbbbbbbbbbbbbb", "cccccccccccccccc"),
		Preimage(round, who, "a", "bbbbbbbbbbbbbbbb|cccccccccccccccc"))
}

func TestSeedAndDraw(cur realm, t *testing.T) {
	r := mustRound(t, cur, "seed", 5, 5)
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r, cur, alice, seal(r, alice, "lucky", saltA)))
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.NoError(t, commitAs(r, cur, bob, seal(r, bob, "dice", saltB)))
	testing.SetRealm(testing.NewUserRealm(carol))
	urequire.NoError(t, commitAs(r, cur, carol, seal(r, carol, "never", saltC)))
	_, err := r.Seed()
	uassert.ErrorIs(t, err, ErrNotClosed)
	testing.SkipHeights(5)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err = revealAs(r, cur, alice, "lucky", saltA)
	urequire.NoError(t, err)
	testing.SetRealm(testing.NewUserRealm(bob))
	_, err = revealAs(r, cur, bob, "dice", saltB)
	urequire.NoError(t, err)
	_, err = r.Seed()
	uassert.ErrorIs(t, err, ErrNotClosed, "carol may still reveal")
	testing.SkipHeights(5)
	s1, err := r.Seed()
	urequire.NoError(t, err)
	uassert.Equal(t, 32, len(s1))
	s2, _ := r.Seed()
	uassert.Equal(t, hex.EncodeToString(s1), hex.EncodeToString(s2), "seed is deterministic")

	for i := 0; i < 50; i++ {
		d := Draw(s1, "d"+itoa(i), 6)
		uassert.True(t, d >= 0 && d < 6)
	}
	uassert.Equal(t, 0, Draw(s1, "x", 1))
	uassert.PanicsWithMessage(t, cur, "sealwax: Draw needs n > 0", func() { Draw(s1, "x", 0) })

	p := Shuffle(s1, "order", 10)
	seen := map[int]bool{}
	for _, v := range p {
		seen[v] = true
	}
	uassert.Equal(t, 10, len(seen), "shuffle is a permutation")
	uassert.Equal(t, 0, len(Shuffle(s1, "x", 0)))
}

func TestDrawIsRoughlyUniform(t *testing.T) {
	seed := []byte("fixed seed for a statistical smoke test")
	counts := make([]int, 6)
	for i := 0; i < 600; i++ {
		counts[Draw(seed, itoa(i), 6)]++
	}
	for face, c := range counts {
		// Expected 100 each; 6 sigma is about 55.
		uassert.True(t, c > 45 && c < 155, "face "+itoa(face)+" count "+itoa(c))
	}
}

func itoa(i int) string {
	if i == 0 {
		return "0"
	}
	neg := i < 0
	if neg {
		i = -i
	}
	var b []byte
	for i > 0 {
		b = append([]byte{byte('0' + i%10)}, b...)
		i /= 10
	}
	if neg {
		return "-" + string(b)
	}
	return string(b)
}

func TestComplete(cur realm, t *testing.T) {
	r := mustRound(t, cur, "complete", 3, 3)
	uassert.False(t, r.Complete(), "empty round is not complete")
	testing.SetRealm(testing.NewUserRealm(alice))
	urequire.NoError(t, commitAs(r, cur, alice, seal(r, alice, "v", saltA)))
	testing.SetRealm(testing.NewUserRealm(bob))
	urequire.NoError(t, commitAs(r, cur, bob, seal(r, bob, "w", saltB)))
	testing.SkipHeights(3)
	testing.SetRealm(testing.NewUserRealm(alice))
	_, err := revealAs(r, cur, alice, "v", saltA)
	urequire.NoError(t, err)
	uassert.False(t, r.Complete())
	testing.SetRealm(testing.NewUserRealm(bob))
	_, err = revealAs(r, cur, bob, "w", saltB)
	urequire.NoError(t, err)
	uassert.True(t, r.Complete())
}
