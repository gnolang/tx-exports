package gnomesgold

import (
	"strconv"
	"strings"
	"testing"

	"chain"
	"chain/banker"

	"gno.land/p/nt/urequire/v0"
)

const pkgPath = "gno.land/r/g1aexcsgxxs04fn7zgdve5p7xzz5kpmhlzczycjc/gnomesgold"

var pkgAddr = chain.PackageAddress(pkgPath)

func addrOf(s string) address { return address(s) }

func balance(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, Denom)
}

// prepSend sets OriginSend and (optionally) issues the coins to the realm,
// simulating the chain moving -send coins into the realm before the call.
// issue=false for calls expected to abort, so a real revert's refund is
// not faked into the realm balance.
func prepSend(send int64, issue bool) {
	if send > 0 {
		testing.SetOriginSend(chain.Coins{{Denom, send}})
		if issue {
			testing.IssueCoins(pkgAddr, chain.Coins{{Denom, send}})
		}
	} else {
		testing.SetOriginSend(chain.Coins{})
	}
}

// Action helpers: testing.SetRealm must run in the same frame that crosses
// into the realm, so each helper sets the user and immediately calls.
func createAs(cur realm, host address, seed int64, title, clue, commitment string, fee int64, hours int) int {
	testing.SetRealm(testing.NewUserRealm(host))
	prepSend(seed, true)
	return CreateHunt(cross(cur), title, clue, commitment, fee, hours)
}

func digAs(cur realm, digger address, fee int64, id, cell int) string {
	testing.SetRealm(testing.NewUserRealm(digger))
	prepSend(fee, true)
	return Dig(cross(cur), id, cell)
}

func closeAs(cur realm, caller address, id int) {
	testing.SetRealm(testing.NewUserRealm(caller))
	prepSend(0, false)
	CloseHunt(cross(cur), id)
}

func cancelAs(cur realm, caller address, id int) {
	testing.SetRealm(testing.NewUserRealm(caller))
	prepSend(0, false)
	CancelHunt(cross(cur), id)
}

func revealAs(cur realm, caller address, id, cell int, salt string) string {
	testing.SetRealm(testing.NewUserRealm(caller))
	prepSend(0, false)
	return Reveal(cross(cur), id, cell, salt)
}

func ghostAs(cur realm, caller address, id int) string {
	testing.SetRealm(testing.NewUserRealm(caller))
	prepSend(0, false)
	return SettleGhost(cross(cur), id)
}

// abortAs requires that calling f as caller (attaching send ugnot, not
// issued) aborts with a message containing substr.
func abortAs(cur realm, t *testing.T, substr string, caller address, send int64, f func(cur realm)) {
	urequire.AbortsContains(t, cur, substr, func(cur realm) {
		testing.SetRealm(testing.NewUserRealm(caller))
		prepSend(send, false)
		f(cur)
	})
}

func TestFullLifecycleWinnerTakesPot(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000001")
	alice := addrOf("g1alice00000000000000000000000000000001")
	bob := addrOf("g1bob0000000000000000000000000000000001")

	id := createAs(cur, host, 10_000_000, "Under the old oak", "third row, they say",
		CommitmentFor(12, "correct horse battery"), 1_000_000, 24)
	if PotOf(id) != 10_000_000 {
		t.Fatalf("pot after create: %d", PotOf(id))
	}
	digAs(cur, alice, 1_000_000, id, 3) // miss
	digAs(cur, bob, 1_000_000, id, 12)  // treasure cell
	if PotOf(id) != 12_000_000 {
		t.Fatalf("pot after digs: %d", PotOf(id))
	}

	closeAs(cur, host, id) // early close; finder still takes everything
	bobBefore := balance(bob)
	msg := revealAs(cur, host, id, 12, "correct horse battery")
	if !strings.Contains(msg, "Gold found") {
		t.Fatalf("reveal msg: %s", msg)
	}
	if got := balance(bob) - bobBefore; got != 12_000_000 {
		t.Fatalf("winner paid %d, want 12000000", got)
	}
	if StatusOf(id) != StatusWon {
		t.Fatalf("status %d", StatusOf(id))
	}
	if EscrowTotal() != 0 || balance(pkgAddr) != 0 {
		t.Fatalf("escrow %d balance %d, want 0/0", EscrowTotal(), balance(pkgAddr))
	}
	if !strings.Contains(StatsOf(bob), "found 1") {
		t.Fatalf("bob stats: %s", StatsOf(bob))
	}
}

func TestUnfoundFullTermHostReclaims(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000002")
	alice := addrOf("g1alice00000000000000000000000000000002")

	id := createAs(cur, host, 5_000_000, "Cellar corner", "",
		CommitmentFor(0, "salt-salt-salt"), 500_000, 1)
	digAs(cur, alice, 500_000, id, 7) // miss

	testing.SkipHeights(721) // > 1h at 5s/block: deadline passes
	hostBefore := balance(host)
	revealAs(cur, host, id, 0, "salt-salt-salt")
	if got := balance(host) - hostBefore; got != 5_500_000 {
		t.Fatalf("host reclaimed %d, want 5500000 (seed+fees)", got)
	}
	if StatusOf(id) != StatusUnfound {
		t.Fatalf("status %d", StatusOf(id))
	}
}

func TestEarlyCloseRefundsFees(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000003")
	alice := addrOf("g1alice00000000000000000000000000000003")
	bob := addrOf("g1bob0000000000000000000000000000000003")

	id := createAs(cur, host, 5_000_000, "Quick hunt", "",
		CommitmentFor(24, "pepper-pepper"), 1_000_000, 72)
	digAs(cur, alice, 1_000_000, id, 1)
	digAs(cur, bob, 1_000_000, id, 2)

	aliceBefore, bobBefore, hostBefore := balance(alice), balance(bob), balance(host)
	closeAs(cur, host, id) // early: deadline is 72h away
	revealAs(cur, host, id, 24, "pepper-pepper")

	if got := balance(alice) - aliceBefore; got != 1_000_000 {
		t.Fatalf("alice refund %d, want 1000000", got)
	}
	if got := balance(bob) - bobBefore; got != 1_000_000 {
		t.Fatalf("bob refund %d, want 1000000", got)
	}
	if got := balance(host) - hostBefore; got != 5_000_000 {
		t.Fatalf("host got %d, want seed only 5000000", got)
	}
}

func TestGhostSplitAmongDiggers(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000004")
	alice := addrOf("g1alice00000000000000000000000000000004")
	bob := addrOf("g1bob0000000000000000000000000000000004")

	id := createAs(cur, host, 10_000_000, "Ghost hunt", "",
		CommitmentFor(5, "never-revealed"), 1_000_000, 1)
	digAs(cur, alice, 1_000_000, id, 5)
	digAs(cur, bob, 1_000_000, id, 6)
	digAs(cur, alice, 1_000_000, id, 7)
	// Pot = 13 GNOT over 3 digs: share 4_333_333, remainder 1 to first digger.

	testing.SkipHeights(721) // past digging deadline, inside reveal window
	abortAs(cur, t, "reveal window is still open", bob, 0, func(cur realm) {
		SettleGhost(cross(cur), id)
	})

	testing.SkipHeights(48 * 720) // past reveal deadline
	aliceBefore, bobBefore := balance(alice), balance(bob)
	ghostAs(cur, bob, id)
	if got := balance(alice) - aliceBefore; got != 2*4_333_333+1 {
		t.Fatalf("alice ghost share %d", got)
	}
	if got := balance(bob) - bobBefore; got != 4_333_333 {
		t.Fatalf("bob ghost share %d", got)
	}
	if StatusOf(id) != StatusGhost {
		t.Fatalf("status %d", StatusOf(id))
	}
	if !strings.Contains(StatsOf(host), "ghosted 1") {
		t.Fatalf("host stats: %s", StatsOf(host))
	}
}

func TestCancelRefundsSeed(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000005")
	id := createAs(cur, host, 3_000_000, "Changed my mind", "",
		CommitmentFor(9, "cancel-cancel"), 100_000, 24)
	hostBefore := balance(host)
	cancelAs(cur, host, id)
	if got := balance(host) - hostBefore; got != 3_000_000 {
		t.Fatalf("cancel refund %d", got)
	}
	if StatusOf(id) != StatusCanceled {
		t.Fatalf("status %d", StatusOf(id))
	}
}

func TestGuards(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000006")
	alice := addrOf("g1alice00000000000000000000000000000006")

	abortAs(cur, t, "seed too small", host, 999_999, func(cur realm) {
		CreateHunt(cross(cur), "x", "", CommitmentFor(1, "12345678"), 10_000, 24)
	})
	abortAs(cur, t, "commitment must be", host, 1_000_000, func(cur realm) {
		CreateHunt(cross(cur), "x", "", "nothex", 10_000, 24)
	})
	abortAs(cur, t, "dig fee must be", host, 1_000_000, func(cur realm) {
		CreateHunt(cross(cur), "x", "", CommitmentFor(1, "12345678"), 2_000_000, 24)
	})

	id := createAs(cur, host, 2_000_000, "Guard hunt", "",
		CommitmentFor(10, "guard-salt-1"), 200_000, 24)

	abortAs(cur, t, "host may not dig", host, 200_000, func(cur realm) {
		Dig(cross(cur), id, 10)
	})
	abortAs(cur, t, "send exactly the dig fee", alice, 199_999, func(cur realm) {
		Dig(cross(cur), id, 10)
	})
	abortAs(cur, t, "cell must be 0..24", alice, 200_000, func(cur realm) {
		Dig(cross(cur), id, 25)
	})

	digAs(cur, alice, 200_000, id, 10)
	abortAs(cur, t, "already been dug", alice, 200_000, func(cur realm) {
		Dig(cross(cur), id, 10)
	})
	abortAs(cur, t, "not waiting for reveal", host, 0, func(cur realm) {
		Reveal(cross(cur), id, 10, "guard-salt-1")
	})
	abortAs(cur, t, "only the host can close", alice, 0, func(cur realm) {
		CloseHunt(cross(cur), id)
	})

	closeAs(cur, host, id)
	abortAs(cur, t, "does not match the commitment", host, 0, func(cur realm) {
		Reveal(cross(cur), id, 10, "wrong-salt-99")
	})

	aliceBefore := balance(alice)
	revealAs(cur, host, id, 10, "guard-salt-1")
	if got := balance(alice) - aliceBefore; got != 2_200_000 {
		t.Fatalf("alice won %d, want 2200000", got)
	}
	abortAs(cur, t, "not waiting for reveal", host, 0, func(cur realm) {
		Reveal(cross(cur), id, 10, "guard-salt-1")
	})
}

func TestRenderPages(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000007")
	alice := addrOf("g1alice00000000000000000000000000000007")
	id := createAs(cur, host, 4_000_000, "Render <script> hunt", "clue | with pipes",
		CommitmentFor(12, "render-salt-1"), 400_000, 24)
	digAs(cur, alice, 400_000, id, 12)

	home := Render("")
	if !strings.Contains(home, "Gnome's Gold") || !strings.Contains(home, "Live hunts") {
		t.Fatalf("home render missing sections:\n%s", home)
	}
	if strings.Contains(home, "<script>") {
		t.Fatalf("home render leaks unsanitized title:\n%s", home)
	}
	page := Render("hunt/" + strconv.Itoa(id))
	if !strings.Contains(page, "The yard") || !strings.Contains(page, "⛏️") {
		t.Fatalf("hunt render missing grid:\n%s", page)
	}
	if !strings.Contains(Render("rules"), "cannot cheat") {
		t.Fatal("rules render missing")
	}
	if !strings.Contains(Render("leaderboard"), "Leaderboard") {
		t.Fatal("leaderboard render missing")
	}
	if !strings.Contains(Render("hunt/9999"), "No such hunt") {
		t.Fatal("unknown hunt render missing")
	}
}

func TestGridFullAutoClosesAndPaysFinder(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000008")
	id := createAs(cur, host, 25_000_000, "Full yard", "",
		CommitmentFor(24, "last-cell-salt"), 1_000_000, 720)
	finder := addrOf("g1finder0000000000000000000000000000008")
	for cell := 0; cell < 25; cell++ {
		digger := addrOf("g1digger00000000000000000000000000000" + strconv.Itoa(cell%10) + strconv.Itoa(cell/10))
		if cell == 24 {
			digger = finder
		}
		digAs(cur, digger, 1_000_000, id, cell)
	}
	if StatusOf(id) != StatusClosed {
		t.Fatalf("grid full should auto-close, status %d", StatusOf(id))
	}
	finderBefore := balance(finder)
	revealAs(cur, host, id, 24, "last-cell-salt")
	if got := balance(finder) - finderBefore; got != 50_000_000 {
		t.Fatalf("finder paid %d, want 50000000 (25 seed + 25 fees)", got)
	}
}

func TestGhostWithNoDigsReturnsSeed(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000009")
	anyone := addrOf("g1anyone0000000000000000000000000000009")
	id := createAs(cur, host, 2_000_000, "Empty yard", "",
		CommitmentFor(3, "empty-yard-salt"), 100_000, 1)
	testing.SkipHeights(721 + 48*720) // past deadline + reveal window
	hostBefore := balance(host)
	ghostAs(cur, anyone, id)
	if got := balance(host) - hostBefore; got != 2_000_000 {
		t.Fatalf("seed returned %d, want 2000000", got)
	}
	if StatusOf(id) != StatusGhost {
		t.Fatalf("status %d", StatusOf(id))
	}
}

func TestDigAfterDeadlineAndCoinsOnNonPayable(cur realm, t *testing.T) {
	host := addrOf("g1host000000000000000000000000000000010")
	alice := addrOf("g1alice00000000000000000000000000000010")
	id := createAs(cur, host, 2_000_000, "Late dig", "",
		CommitmentFor(3, "late-dig-salt"), 100_000, 1)
	abortAs(cur, t, "do not send coins", host, 100_000, func(cur realm) {
		CloseHunt(cross(cur), id)
	})
	testing.SkipHeights(721)
	abortAs(cur, t, "deadline has passed", alice, 100_000, func(cur realm) {
		Dig(cross(cur), id, 3)
	})
}

func TestCommitmentVector(cur realm, t *testing.T) {
	// Cross-checked against Python hashlib.sha256 and the web frontend:
	// sha256("gnomesgold:v1:12:demo-salt-123").
	want := "8534a5cce74724d5d6dc943d8fa0bc5d55c0e0d5c7c03a8176e253c75d89f81b"
	if got := CommitmentFor(12, "demo-salt-123"); got != want {
		t.Fatalf("commitment %s, want %s", got, want)
	}
}
