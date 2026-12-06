package uncork

import (
	"strconv"
	"strings"
	"testing"

	"gno.land/p/g139fuw5e4twcfzcvzcm02fs553wp2xng98wxw27/commitreveal"
	"gno.land/p/nt/testutils/v0"
)

func wantErr(t *testing.T, got, want error) {
	if got != want {
		t.Fatalf("expected error %v, got %v", want, got)
	}
}

// The tests below use the internal functions with explicit callers and
// heights, so they do not depend on the chain's runtime.
// In every test: creation at block 1000, commit until 1010, reveal until 1020.

func newRaffle(t *testing.T, minReveals int) int {
	id, err := createRaffle("g1creator", "Who buys the next round?", 10, 10, minReveals, 1000)
	if err != nil {
		t.Fatalf("createRaffle failed: %v", err)
	}
	return id
}

func join(t *testing.T, id int, player, secret string) {
	if err := commitTo(id, player, ComputeCommitment(player, secret), 1005); err != nil {
		t.Fatalf("commit %s failed: %v", player, err)
	}
}

func reveal(t *testing.T, id int, player, secret string) {
	if err := revealFor(id, player, secret, 1015); err != nil {
		t.Fatalf("reveal %s failed: %v", player, err)
	}
}

func TestCreateRaffleValidation(t *testing.T) {
	cases := []struct {
		title  string
		cb, rb int64
		min    int
		want   error
	}{
		{"", 10, 10, 1, ErrBadTitle},
		{"   ", 10, 10, 1, ErrBadTitle},
		{strings.Repeat("x", 81), 10, 10, 1, ErrBadTitle},
		{"ok", 0, 10, 1, ErrBadWindow},
		{"ok", 10, 0, 1, ErrBadWindow},
		{"ok", maxWindow + 1, 10, 1, ErrBadWindow},
		{"ok", 10, 10, 0, ErrBadMin},
		{"ok", 10, 10, maxMinReveals + 1, ErrBadMin},
	}
	for i, c := range cases {
		_, err := createRaffle("g1creator", c.title, c.cb, c.rb, c.min, 1000)
		if err != c.want {
			t.Fatalf("case %d: expected %v, got %v", i, c.want, err)
		}
	}
}

func TestHappyPath(t *testing.T) {
	id := newRaffle(t, 2)
	join(t, id, "g1happy-a", "secret-a-0123456789abcdef")
	join(t, id, "g1happy-b", "secret-b-0123456789abcdef")
	join(t, id, "g1happy-c", "secret-c-0123456789abcdef")
	reveal(t, id, "g1happy-a", "secret-a-0123456789abcdef")
	reveal(t, id, "g1happy-b", "secret-b-0123456789abcdef")
	reveal(t, id, "g1happy-c", "secret-c-0123456789abcdef")

	if err := finalizeRaffle(id, 1021); err != nil {
		t.Fatalf("finalize failed: %v", err)
	}
	rf := raffles[id]
	if !rf.Done || rf.Aborted || len(rf.Seed) != 64 {
		t.Fatalf("bad final state: done=%v aborted=%v seed=%q", rf.Done, rf.Aborted, rf.Seed)
	}
	if rf.Winner != "g1happy-a" && rf.Winner != "g1happy-b" && rf.Winner != "g1happy-c" {
		t.Fatalf("winner %q is not a player", rf.Winner)
	}
	if stats[rf.Winner].Wins != 1 {
		t.Fatal("winner's win was not recorded")
	}
	if len(rf.Forfeited) != 0 {
		t.Fatalf("nobody should have forfeited, got %v", rf.Forfeited)
	}
	wantErr(t, finalizeRaffle(id, 1022), ErrAlreadyDone)
}

func TestNoShowIsRecorded(t *testing.T) {
	id := newRaffle(t, 1)
	join(t, id, "g1show", "secret-show-0123456789abcdef")
	join(t, id, "g1noshow", "secret-noshow-0123456789abcdef")
	reveal(t, id, "g1show", "secret-show-0123456789abcdef")

	if err := finalizeRaffle(id, 1021); err != nil {
		t.Fatalf("finalize failed: %v", err)
	}
	rf := raffles[id]
	if rf.Aborted || rf.Winner != "g1show" {
		t.Fatalf("expected g1show to win, got aborted=%v winner=%q", rf.Aborted, rf.Winner)
	}
	if len(rf.Forfeited) != 1 || rf.Forfeited[0] != "g1noshow" {
		t.Fatalf("expected g1noshow forfeited, got %v", rf.Forfeited)
	}
	if stats["g1noshow"].Forfeits != 1 || stats["g1show"].Forfeits != 0 {
		t.Fatal("forfeit counters are wrong")
	}
}

func TestAbortedRaffleStillRecordsForfeits(t *testing.T) {
	id := newRaffle(t, 2)
	join(t, id, "g1abort-a", "secret-a-0123456789abcdef")
	join(t, id, "g1abort-b", "secret-b-0123456789abcdef")
	reveal(t, id, "g1abort-a", "secret-a-0123456789abcdef")

	// Must return nil so the aborted state and the forfeits are saved.
	if err := finalizeRaffle(id, 1021); err != nil {
		t.Fatalf("aborting should not return an error, got %v", err)
	}
	rf := raffles[id]
	if !rf.Done || !rf.Aborted || rf.Winner != "" || rf.Seed != "" {
		t.Fatalf("bad aborted state: %+v", rf)
	}
	if len(rf.Forfeited) != 1 || rf.Forfeited[0] != "g1abort-b" {
		t.Fatalf("forfeits not recorded: %v", rf.Forfeited)
	}
	if stats["g1abort-b"].Forfeits != 1 {
		t.Fatal("forfeit counter not updated")
	}
	wantErr(t, finalizeRaffle(id, 1022), ErrAlreadyDone)
}

func TestErrorsAreReported(t *testing.T) {
	wantErr(t, commitTo(9999, "g1x", ComputeCommitment("g1x", "s"), 1005), ErrNoRaffle)
	wantErr(t, revealFor(-1, "g1x", "s", 1015), ErrNoRaffle)
	wantErr(t, finalizeRaffle(9999, 1021), ErrNoRaffle)

	id := newRaffle(t, 1)
	good := ComputeCommitment("g1err", "secret-err-0123456789abcdef")

	wantErr(t, commitTo(id, "g1err", good, 1011), commitreveal.ErrWrongPhase)
	wantErr(t, commitTo(id, "g1err", "nothex", 1005), commitreveal.ErrBadCommitment)
	if err := commitTo(id, "g1err", good, 1005); err != nil {
		t.Fatal(err)
	}
	wantErr(t, commitTo(id, "g1err", good, 1006), commitreveal.ErrAlreadyCommitted)

	wantErr(t, revealFor(id, "g1err", "secret-err-0123456789abcdef", 1005), commitreveal.ErrWrongPhase)
	wantErr(t, revealFor(id, "g1err", "wrong", 1015), commitreveal.ErrMismatch)
	wantErr(t, revealFor(id, "g1stranger", "x", 1015), commitreveal.ErrNotCommitted)
	wantErr(t, finalizeRaffle(id, 1005), commitreveal.ErrWrongPhase)

	if len(raffles[id].Committed) != 1 {
		t.Fatal("rejected commits must not be stored")
	}
}

func TestSecretQuery(t *testing.T) {
	id := newRaffle(t, 1)
	join(t, id, "g1secret", "secret-q-0123456789abcdef")
	if Secret(id, "g1secret") != "" {
		t.Fatal("secret must stay hidden before the reveal")
	}
	reveal(t, id, "g1secret", "secret-q-0123456789abcdef")
	if Secret(id, "g1secret") != "secret-q-0123456789abcdef" {
		t.Fatal("secret should be readable after the reveal")
	}
	if Secret(9999, "g1secret") != "" {
		t.Fatal("unknown raffle should return an empty string")
	}
}

func TestComputeCommitmentMatchesPackage(t *testing.T) {
	if ComputeCommitment("g1a", "s") != commitreveal.MakeCommitment("g1a", "s") {
		t.Fatal("ComputeCommitment must match the commitreveal package")
	}
}

func TestEscRemovesMarkdownTricks(t *testing.T) {
	in := "Win [free](http://evil.example) <b>now</b>\n# `hack` | cell"
	out := esc(in)
	for _, bad := range []string{"[", "]", "(", ")", "<", ">", "`", "|", "#", "\n"} {
		if strings.Contains(out, bad) {
			t.Fatalf("esc left %q in %q", bad, out)
		}
	}
	if !strings.Contains(out, "Win") {
		t.Fatal("esc should keep normal text")
	}
}

func TestRenderPages(t *testing.T) {
	id, err := createRaffle("g1creator", "Render [me](http://evil.example)", 10, 10, 1, 1000)
	if err != nil {
		t.Fatal(err)
	}
	join(t, id, "g1render", "secret-r-0123456789abcdef")

	home := Render("")
	if !strings.Contains(home, "Uncork") || !strings.Contains(home, "Render") {
		t.Fatal("home page should show the title and the raffle")
	}
	page := Render(strconv.Itoa(id))
	if !strings.Contains(page, "Raffle #"+strconv.Itoa(id)) {
		t.Fatal("raffle page should show its number")
	}
	if strings.Contains(page, "](http://evil.example)") {
		t.Fatal("raffle titles must not inject links")
	}
	if page != Render("raffle/"+strconv.Itoa(id)) {
		t.Fatal("raffle/<id> and <id> should show the same page")
	}
	if !strings.Contains(Render("9999"), "Not found") || !strings.Contains(Render("abc"), "Not found") {
		t.Fatal("unknown pages should say not found")
	}
}

// This test goes through the real public functions, including the caller and
// block height from the runtime. It needs a realm context, hence cur realm.
func TestPublicFunctionsEndToEnd(cur realm, t *testing.T) {
	alice := testutils.TestAddress("alice-e2e")
	bob := testutils.TestAddress("bob-e2e")
	aliceSecret := "alice-e2e-secret-0123456789abcdef"
	bobSecret := "bob-e2e-secret-fedcba9876543210"

	testing.SetRealm(testing.NewUserRealm(alice))
	id := CreateRaffle(cross(cur), "End to end", 10, 10, 2)

	Commit(cross(cur), id, ComputeCommitment(alice.String(), aliceSecret))
	testing.SetRealm(testing.NewUserRealm(bob))
	Commit(cross(cur), id, ComputeCommitment(bob.String(), bobSecret))

	testing.SkipHeights(11)

	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, aliceSecret)
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, bobSecret)

	// everyone has revealed, so it can be finalized early
	Finalize(cross(cur), id)

	rf := raffles[id]
	if !rf.Done || rf.Aborted {
		t.Fatalf("raffle should be finished with a winner: %+v", rf)
	}
	if rf.Winner != alice.String() && rf.Winner != bob.String() {
		t.Fatalf("winner %q is not a player", rf.Winner)
	}
	if rf.Creator != alice.String() {
		t.Fatalf("creator should be the caller, got %q", rf.Creator)
	}
	if !strings.Contains(Render(strconv.Itoa(id)), "Winner") {
		t.Fatal("finished raffle page should show the winner")
	}
}
