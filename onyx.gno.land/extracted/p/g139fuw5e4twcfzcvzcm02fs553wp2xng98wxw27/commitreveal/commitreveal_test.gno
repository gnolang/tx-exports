package commitreveal

import (
	"testing"
)

const (
	commitEnd = int64(10)
	revealEnd = int64(20)
)

type entry struct {
	player string
	secret string
}

var (
	alice = entry{"g1alice", "alice-secret-0123456789abcdef"}
	bob   = entry{"g1bob", "bob-secret-fedcba9876543210"}
	carol = entry{"g1carol", "carol-secret-1a2b3c4d5e6f7a8b"}
)

func wantErr(t *testing.T, got, want error) {
	if got != want {
		t.Fatalf("expected error %v, got %v", want, got)
	}
}

func mustRound(t *testing.T, id string, minReveals int) *Round {
	r, err := NewRound(id, commitEnd, revealEnd, minReveals)
	if err != nil {
		t.Fatalf("NewRound failed: %v", err)
	}
	return r
}

func commitAll(t *testing.T, r *Round, entries ...entry) {
	for _, e := range entries {
		if err := r.Commit(e.player, MakeCommitment(e.player, e.secret), 5); err != nil {
			t.Fatalf("commit %s failed: %v", e.player, err)
		}
	}
}

func revealAll(t *testing.T, r *Round, entries ...entry) {
	for _, e := range entries {
		if err := r.Reveal(e.player, e.secret, 15); err != nil {
			t.Fatalf("reveal %s failed: %v", e.player, err)
		}
	}
}

// finalizedRound runs a full successful round with the given entries.
func finalizedRound(t *testing.T, id string, entries ...entry) *Round {
	r := mustRound(t, id, 1)
	commitAll(t, r, entries...)
	revealAll(t, r, entries...)
	if err := r.Finalize(25); err != nil {
		t.Fatalf("finalize failed: %v", err)
	}
	return r
}

// ---- commitments ----

func TestMakeCommitment(t *testing.T) {
	a := MakeCommitment("g1alice", "secret")
	if len(a) != 64 || !validCommitment(a) {
		t.Fatalf("commitment should be 64 lowercase hex chars, got %q", a)
	}
	if a != MakeCommitment("g1alice", "secret") {
		t.Fatal("commitment must be deterministic")
	}
	if a == MakeCommitment("g1bob", "secret") {
		t.Fatal("commitment must depend on the player")
	}
	if a == MakeCommitment("g1alice", "secret2") {
		t.Fatal("commitment must depend on the secret")
	}
	if MakeCommitment("ab", "c") == MakeCommitment("a", "bc") {
		t.Fatal("player/secret boundary must be unambiguous")
	}
}

// ---- configuration and phases ----

func TestNewRoundValidation(t *testing.T) {
	cases := []struct {
		id         string
		ce, re     int64
		minReveals int
	}{
		{"", 10, 20, 1},
		{"r", -1, 20, 1},
		{"r", 10, 10, 1},
		{"r", 10, 5, 1},
		{"r", 10, 20, 0},
	}
	for i, c := range cases {
		if _, err := NewRound(c.id, c.ce, c.re, c.minReveals); err != ErrBadConfig {
			t.Fatalf("case %d: expected ErrBadConfig, got %v", i, err)
		}
	}
	if _, err := NewRound("ok", 10, 20, 1); err != nil {
		t.Fatalf("valid config rejected: %v", err)
	}
}

func TestPhaseBoundaries(t *testing.T) {
	r := mustRound(t, "r1", 1)
	cases := []struct {
		height int64
		want   Phase
	}{
		{0, PhaseCommit},
		{commitEnd, PhaseCommit},
		{commitEnd + 1, PhaseReveal},
		{revealEnd, PhaseReveal},
		{revealEnd + 1, PhaseClosed},
	}
	for _, c := range cases {
		if got := r.Phase(c.height); got != c.want {
			t.Fatalf("height %d: expected %s, got %s", c.height, c.want, got)
		}
	}
}

// ---- happy path ----

func TestFullRound(t *testing.T) {
	r := mustRound(t, "r1", 2)
	commitAll(t, r, alice, bob, carol)
	if r.CommitCount() != 3 || r.RevealCount() != 0 {
		t.Fatal("unexpected counts after commit phase")
	}
	revealAll(t, r, carol, alice, bob)
	if err := r.Finalize(25); err != nil {
		t.Fatalf("finalize: %v", err)
	}
	if !r.IsFinalized() || r.IsAborted() {
		t.Fatal("round should be finalized, not aborted")
	}
	seed, err := r.Seed()
	if err != nil || len(seed) != 64 {
		t.Fatalf("bad seed %q, err %v", seed, err)
	}
	parts := r.Participants()
	if len(parts) != 3 || parts[0] != alice.player || parts[1] != bob.player || parts[2] != carol.player {
		t.Fatalf("participants should be in commit order, got %v", parts)
	}
	forfeited, err := r.Forfeited()
	if err != nil || len(forfeited) != 0 {
		t.Fatalf("nobody should have forfeited, got %v (%v)", forfeited, err)
	}
}

func TestSeedIndependentOfRevealOrder(t *testing.T) {
	r1 := mustRound(t, "same-id", 1)
	commitAll(t, r1, alice, bob, carol)
	revealAll(t, r1, alice, bob, carol)
	_ = r1.Finalize(25)

	r2 := mustRound(t, "same-id", 1)
	commitAll(t, r2, alice, bob, carol)
	revealAll(t, r2, carol, bob, alice)
	_ = r2.Finalize(25)

	s1, _ := r1.Seed()
	s2, _ := r2.Seed()
	if s1 != s2 {
		t.Fatal("seed must not depend on the order of reveals")
	}
}

func TestSeedSensitivity(t *testing.T) {
	base := finalizedRound(t, "id-1", alice, bob)
	baseSeed, _ := base.Seed()

	otherID := finalizedRound(t, "id-2", alice, bob)
	s, _ := otherID.Seed()
	if s == baseSeed {
		t.Fatal("round id must change the seed")
	}

	changed := entry{bob.player, bob.secret + "x"}
	otherSecret := finalizedRound(t, "id-1", alice, changed)
	s, _ = otherSecret.Seed()
	if s == baseSeed {
		t.Fatal("changing one secret must change the seed")
	}

	fewer := finalizedRound(t, "id-1", alice)
	s, _ = fewer.Seed()
	if s == baseSeed {
		t.Fatal("removing a participant must change the seed")
	}
}

// ---- commit rules ----

func TestCommitRejections(t *testing.T) {
	r := mustRound(t, "r1", 1)
	good := MakeCommitment(alice.player, alice.secret)

	wantErr(t, r.Commit("", good, 5), ErrEmptyPlayer)
	wantErr(t, r.Commit(alice.player, good, commitEnd+1), ErrWrongPhase)
	wantErr(t, r.Commit(alice.player, "abc", 5), ErrBadCommitment)
	wantErr(t, r.Commit(alice.player, "", 5), ErrBadCommitment)

	upper := "ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789"
	wantErr(t, r.Commit(alice.player, upper, 5), ErrBadCommitment)

	notHex := "zz" + good[2:]
	wantErr(t, r.Commit(alice.player, notHex, 5), ErrBadCommitment)

	if err := r.Commit(alice.player, good, commitEnd); err != nil {
		t.Fatalf("commit at the last allowed height failed: %v", err)
	}
	wantErr(t, r.Commit(alice.player, good, 6), ErrAlreadyCommitted)
	if r.CommitCount() != 1 {
		t.Fatal("rejected commits must not be stored")
	}
}

// ---- reveal rules ----

func TestRevealRejections(t *testing.T) {
	r := mustRound(t, "r1", 1)
	commitAll(t, r, alice, bob)

	// still in the commit phase
	wantErr(t, r.Reveal(alice.player, alice.secret, commitEnd), ErrWrongPhase)

	// not committed
	wantErr(t, r.Reveal(carol.player, carol.secret, 15), ErrNotCommitted)

	// wrong secret
	wantErr(t, r.Reveal(alice.player, "wrong", 15), ErrMismatch)

	// empty secret
	wantErr(t, r.Reveal(alice.player, "", 15), ErrEmptySecret)

	// someone else's secret under your name
	wantErr(t, r.Reveal(alice.player, bob.secret, 15), ErrMismatch)

	// after the reveal window
	wantErr(t, r.Reveal(alice.player, alice.secret, revealEnd+1), ErrWrongPhase)

	// success, then double reveal
	if err := r.Reveal(alice.player, alice.secret, revealEnd); err != nil {
		t.Fatalf("reveal at the last allowed height failed: %v", err)
	}
	wantErr(t, r.Reveal(alice.player, alice.secret, 15), ErrAlreadyRevealed)
	if !r.HasRevealed(alice.player) || r.HasRevealed(bob.player) {
		t.Fatal("reveal flags are wrong")
	}
}

func TestCopiedCommitmentIsUseless(t *testing.T) {
	r := mustRound(t, "r1", 1)
	aliceCommit := MakeCommitment(alice.player, alice.secret)

	// Mallory copies Alice's commitment hash exactly.
	if err := r.Commit(alice.player, aliceCommit, 5); err != nil {
		t.Fatal(err)
	}
	if err := r.Commit("g1mallory", aliceCommit, 6); err != nil {
		t.Fatal(err)
	}
	if err := r.Reveal(alice.player, alice.secret, 15); err != nil {
		t.Fatal(err)
	}
	// Once Alice reveals her secret, Mallory still cannot use it.
	wantErr(t, r.Reveal("g1mallory", alice.secret, 16), ErrMismatch)
}

// ---- finalize rules ----

func TestNonRevealerIsForfeited(t *testing.T) {
	r := mustRound(t, "r1", 2)
	commitAll(t, r, alice, bob, carol)
	revealAll(t, r, alice, bob)

	if _, err := r.Forfeited(); err != ErrNotFinalized {
		t.Fatalf("Forfeited before finalize should fail, got %v", err)
	}
	if err := r.Finalize(revealEnd + 1); err != nil {
		t.Fatalf("finalize with enough reveals should succeed: %v", err)
	}
	forfeited, err := r.Forfeited()
	if err != nil || len(forfeited) != 1 || forfeited[0] != carol.player {
		t.Fatalf("expected carol forfeited, got %v (%v)", forfeited, err)
	}

	// Seed must exclude carol: same as a round where only alice and bob took part.
	ref := finalizedRound(t, "r1", alice, bob)
	s1, _ := r.Seed()
	s2, _ := ref.Seed()
	if s1 != s2 {
		t.Fatal("non-revealers must not influence the seed")
	}
}

func TestAbortedWhenTooFewReveals(t *testing.T) {
	r := mustRound(t, "r1", 3)
	commitAll(t, r, alice, bob, carol)
	revealAll(t, r, alice, bob)

	wantErr(t, r.Finalize(revealEnd+1), ErrNotEnoughReveals)
	if !r.IsAborted() || r.IsFinalized() {
		t.Fatal("round should be aborted")
	}
	if _, err := r.Seed(); err != ErrNotEnoughReveals {
		t.Fatalf("Seed on aborted round: %v", err)
	}
	if _, err := r.IntN(0, 5); err != ErrNotEnoughReveals {
		t.Fatalf("IntN on aborted round: %v", err)
	}
	forfeited, err := r.Forfeited()
	if err != nil || len(forfeited) != 1 || forfeited[0] != carol.player {
		t.Fatalf("aborted rounds must still report forfeits, got %v (%v)", forfeited, err)
	}
	wantErr(t, r.Finalize(revealEnd+2), ErrAlreadyFinalized)
}

func TestNoCommitsAborts(t *testing.T) {
	r := mustRound(t, "r1", 1)
	wantErr(t, r.Finalize(revealEnd+1), ErrNotEnoughReveals)
}

func TestFinalizeTiming(t *testing.T) {
	// too early: commit phase
	r := mustRound(t, "r1", 1)
	commitAll(t, r, alice, bob)
	wantErr(t, r.Finalize(5), ErrWrongPhase)

	// reveal phase, but bob has not revealed yet
	if err := r.Reveal(alice.player, alice.secret, 15); err != nil {
		t.Fatal(err)
	}
	wantErr(t, r.Finalize(16), ErrWrongPhase)

	// reveal phase and everyone has revealed: early finalize is allowed
	if err := r.Reveal(bob.player, bob.secret, 17); err != nil {
		t.Fatal(err)
	}
	if err := r.Finalize(18); err != nil {
		t.Fatalf("early finalize should work once everyone revealed: %v", err)
	}
}

func TestNothingAcceptedAfterFinalize(t *testing.T) {
	r := finalizedRound(t, "r1", alice, bob)
	wantErr(t, r.Commit(carol.player, MakeCommitment(carol.player, carol.secret), 5), ErrAlreadyFinalized)
	wantErr(t, r.Reveal(alice.player, alice.secret, 15), ErrAlreadyFinalized)
	wantErr(t, r.Finalize(30), ErrAlreadyFinalized)
}

func TestResultsUnavailableBeforeFinalize(t *testing.T) {
	r := mustRound(t, "r1", 1)
	commitAll(t, r, alice)
	if _, err := r.Seed(); err != ErrNotFinalized {
		t.Fatalf("Seed: %v", err)
	}
	if _, err := r.Uint64(0); err != ErrNotFinalized {
		t.Fatalf("Uint64: %v", err)
	}
	if _, err := r.IntN(0, 3); err != ErrNotFinalized {
		t.Fatalf("IntN: %v", err)
	}
	if _, err := r.PickWinner(0); err != ErrNotFinalized {
		t.Fatalf("PickWinner: %v", err)
	}
	if _, err := r.Shuffle(0, 3); err != ErrNotFinalized {
		t.Fatalf("Shuffle: %v", err)
	}
}

// ---- derived randomness ----

func TestIntNRangeAndDeterminism(t *testing.T) {
	r := finalizedRound(t, "r1", alice, bob, carol)

	for n := 1; n <= 12; n++ {
		for nonce := 0; nonce < 50; nonce++ {
			v, err := r.IntN(nonce, n)
			if err != nil {
				t.Fatalf("IntN(%d,%d): %v", nonce, n, err)
			}
			if v < 0 || v >= n {
				t.Fatalf("IntN(%d,%d) out of range: %d", nonce, n, v)
			}
			again, _ := r.IntN(nonce, n)
			if again != v {
				t.Fatalf("IntN(%d,%d) is not deterministic", nonce, n)
			}
		}
	}
	if v, _ := r.IntN(7, 1); v != 0 {
		t.Fatal("IntN with n=1 must return 0")
	}
}

func TestIntNBadArguments(t *testing.T) {
	r := finalizedRound(t, "r1", alice)
	if _, err := r.IntN(0, 0); err != ErrBadRange {
		t.Fatalf("n=0: %v", err)
	}
	if _, err := r.IntN(0, -3); err != ErrBadRange {
		t.Fatalf("n<0: %v", err)
	}
	if _, err := r.IntN(-1, 5); err != ErrBadRange {
		t.Fatalf("nonce<0: %v", err)
	}
	if _, err := r.Uint64(-1); err != ErrBadRange {
		t.Fatalf("Uint64 nonce<0: %v", err)
	}
}

func TestIntNRoughlyUniform(t *testing.T) {
	r := finalizedRound(t, "uniformity", alice, bob, carol)
	counts := make([]int, 4)
	const draws = 2000
	for nonce := 0; nonce < draws; nonce++ {
		v, err := r.IntN(nonce, 4)
		if err != nil {
			t.Fatal(err)
		}
		counts[v]++
	}
	for i, c := range counts {
		// expected 500 each; allow a very wide margin so the test is stable
		if c < 350 || c > 650 {
			t.Fatalf("bucket %d has %d of %d draws, distribution looks skewed: %v", i, c, draws, counts)
		}
	}
}

func TestDifferentSeedsGiveDifferentStreams(t *testing.T) {
	a := finalizedRound(t, "round-a", alice, bob)
	b := finalizedRound(t, "round-b", alice, bob)
	same := 0
	for nonce := 0; nonce < 32; nonce++ {
		x, _ := a.Uint64(nonce)
		y, _ := b.Uint64(nonce)
		if x == y {
			same++
		}
	}
	if same != 0 {
		t.Fatalf("different seeds should not produce identical values, got %d matches", same)
	}
}

func TestPickWinner(t *testing.T) {
	r := mustRound(t, "r1", 1)
	commitAll(t, r, alice, bob, carol)
	revealAll(t, r, alice, carol) // bob never reveals
	if err := r.Finalize(revealEnd + 1); err != nil {
		t.Fatal(err)
	}
	for nonce := 0; nonce < 40; nonce++ {
		w, err := r.PickWinner(nonce)
		if err != nil {
			t.Fatal(err)
		}
		if w != alice.player && w != carol.player {
			t.Fatalf("winner %q must be a participant who revealed", w)
		}
		again, _ := r.PickWinner(nonce)
		if again != w {
			t.Fatal("PickWinner must be deterministic")
		}
	}
}

func TestShuffle(t *testing.T) {
	r := finalizedRound(t, "r1", alice, bob, carol)

	perm, err := r.Shuffle(0, 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(perm) != 10 {
		t.Fatalf("expected 10 items, got %d", len(perm))
	}
	seen := make([]bool, 10)
	for _, v := range perm {
		if v < 0 || v >= 10 || seen[v] {
			t.Fatalf("not a valid permutation: %v", perm)
		}
		seen[v] = true
	}
	again, _ := r.Shuffle(0, 10)
	for i := range perm {
		if perm[i] != again[i] {
			t.Fatal("Shuffle must be deterministic")
		}
	}
	empty, err := r.Shuffle(0, 0)
	if err != nil || len(empty) != 0 {
		t.Fatalf("Shuffle of 0 items: %v %v", empty, err)
	}
	if _, err := r.Shuffle(0, -1); err != ErrBadRange {
		t.Fatalf("negative size: %v", err)
	}
}
