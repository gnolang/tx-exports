package fairpick

import (
	"testing"

	"gno.land/p/nt/testutils/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

const (
	sa = "alice-secret-0001"
	sb = "bob-secret-000002"
	sc = "carol-secret-0003"
)

func three(t *testing.T) *Draw {
	d := New(10)
	for _, c := range []struct {
		a address
		s string
	}{{alice, sa}, {bob, sb}, {carol, sc}} {
		if err := d.Commit(c.a, CommitmentFor(c.s, c.a)); err != nil {
			t.Fatal(err)
		}
	}
	if err := d.Close(100); err != nil {
		t.Fatal(err)
	}
	return d
}

func TestHappyPath(t *testing.T) {
	d := three(t)
	for _, c := range []struct {
		a address
		s string
	}{{alice, sa}, {bob, sb}, {carol, sc}} {
		if err := d.Reveal(c.a, c.s, 105); err != nil {
			t.Fatal(err)
		}
	}
	got, err := d.Settle(105)
	if err != nil {
		t.Fatal(err)
	}
	seed := SeedOf(d.Players)
	want := d.Players[IndexFromSeed(seed, 3)].Addr
	if got != want || d.PickedSilent {
		t.Fatalf("got %s want %s silent=%v", got, want, d.PickedSilent)
	}
	if _, err := d.Settle(106); err != ErrSettled {
		t.Fatalf("second settle: %v", err)
	}
}

func TestSilentPlayerIsPicked(t *testing.T) {
	d := three(t)
	d.Reveal(alice, sa, 101)
	d.Reveal(bob, sb, 101)
	// carol sees the result coming and stays silent
	if _, err := d.Settle(110); err != ErrTooEarly {
		t.Fatalf("settle inside window: %v", err)
	}
	got, err := d.Settle(111)
	if err != nil {
		t.Fatal(err)
	}
	if got != carol || !d.PickedSilent {
		t.Fatalf("silent player should be picked, got %s", got)
	}
}

func TestRejects(t *testing.T) {
	d := New(5)
	if err := d.Commit(alice, "abc"); err != ErrBadCommitment {
		t.Fatalf("short commitment: %v", err)
	}
	d.Commit(alice, CommitmentFor(sa, alice))
	if err := d.Commit(alice, CommitmentFor(sa, alice)); err != ErrAlreadyJoined {
		t.Fatalf("double commit: %v", err)
	}
	if err := d.Close(1); err != ErrTooFew {
		t.Fatalf("close with one player: %v", err)
	}
	d.Commit(bob, CommitmentFor(sb, bob))
	d.Close(1)
	if err := d.Commit(carol, CommitmentFor(sc, carol)); err != ErrNotCommitPhase {
		t.Fatalf("late commit: %v", err)
	}
	if err := d.Reveal(carol, sc, 2); err != ErrNotPlayer {
		t.Fatalf("stranger reveal: %v", err)
	}
	if err := d.Reveal(alice, "wrong-secret-xxxx", 2); err != ErrBadReveal {
		t.Fatalf("wrong secret: %v", err)
	}
	if err := d.Reveal(alice, sa, 7); err != ErrNotRevealPhase {
		t.Fatalf("reveal after window: %v", err)
	}
	// someone else cannot reveal alice's secret as their own
	if err := d.Reveal(bob, sa, 2); err != ErrBadReveal {
		t.Fatalf("stolen secret: %v", err)
	}
}

func TestShortSecretRefused(t *testing.T) {
	d := New(5)
	d.Commit(alice, CommitmentFor("short", alice))
	d.Commit(bob, CommitmentFor(sb, bob))
	d.Close(1)
	if err := d.Reveal(alice, "short", 2); err != ErrShortSecret {
		t.Fatalf("short secret: %v", err)
	}
}

func TestIndexSpread(t *testing.T) {
	// 3,000 different seeds over 3 seats: each seat should land near 1,000.
	counts := make([]int, 3)
	for i := 0; i < 3000; i++ {
		var s [32]byte
		s = sha256Sum(string(rune('a'+i%26)) + itoa(i))
		counts[IndexFromSeed(s, 3)]++
	}
	for i, c := range counts {
		if c < 850 || c > 1150 {
			t.Fatalf("seat %d got %d of 3000", i, c)
		}
	}
}

func TestTwoQuietPlayers(t *testing.T) {
	d := three(t)
	d.Reveal(alice, sa, 101)
	got, err := d.Settle(111)
	if err != nil {
		t.Fatal(err)
	}
	if got != bob && got != carol {
		t.Fatalf("pick must be one of the quiet players, got %s", got)
	}
	seed := SeedOf(d.Players)
	quiet := []address{bob, carol}
	if got != quiet[IndexFromSeed(seed, 2)] {
		t.Fatal("pick does not follow the seed")
	}
}
