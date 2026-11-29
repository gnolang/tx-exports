package brinewar

import (
	"crypto/sha256"
	"strconv"
	"strings"
	"testing"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

const (
	inviteKey    = "03a107bff3ce10be1d70dd18e74bc09967e4d6309ba50d5f1ddc8664125531b8"
	inviteForBob = "8a501e399b4fadccf73138cf72c47ed5037ea9037780ae4989a67521bf82e11419709590bb990409afb8cbc09fa7d2295792b89cca0b0aeab1545f576ae88501"
	inviteBattle = 901
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

type board struct {
	cells []int
	salts []seabed.Hash
}

func saltsFor(seed int) []seabed.Hash {
	s := make([]seabed.Hash, seabed.Cells)
	for i := range s {
		s[i] = seabed.Hash(sha256.Sum256([]byte{byte(seed), byte(i)}))
	}
	return s
}

func fleet(offset int) board {
	c := make([]int, seabed.Cells)
	for _, i := range []int{0, 1, 2, 3, 20, 21, 22, 26, 27, 28, 40, 41, 44, 45, 48, 49, 60, 62, 64, 66} {
		c[(i+offset)%seabed.Cells] = 1
	}
	return board{c, saltsFor(offset)}
}

func scattered() board {
	c := make([]int, seabed.Cells)
	for row := 0; row < seabed.Size; row += 2 {
		for col := 0; col < 8; col += 2 {
			c[row*seabed.Size+col] = 1
		}
	}
	return board{c, saltsFor(200)}
}

func (b board) cellsText() string {
	return fleetString(b.cells)
}

func (b board) saltsHex() string {
	var sb strings.Builder
	for _, h := range b.salts {
		sb.WriteString(h.String())
	}
	return sb.String()
}

func (b board) root() string { return seabed.BoardRoot(b.cells, b.salts).String() }

func (b board) proof(i int) string {
	var sb strings.Builder
	for _, h := range seabed.Proof(b.cells, b.salts, i) {
		sb.WriteString(h.String())
	}
	return sb.String()
}

func (b board) ships() []int {
	out := []int{}
	for i, c := range b.cells {
		if c == 1 {
			out = append(out, i)
		}
	}
	return out
}

func (b board) water() []int {
	out := []int{}
	for i, c := range b.cells {
		if c == 0 {
			out = append(out, i)
		}
	}
	return out
}

func exchange(t *testing.T, b *Battle, shooter address, target address, at board, cell int) {
	t.Helper()
	if err := b.fire(shooter, cell, now()); err != nil {
		t.Fatalf("fire %d: %v", cell, err)
	}
	if err := b.answer(target, cell, at.cells[cell] == 1, at.salts[cell], seabed.Proof(at.cells, at.salts, cell), now()); err != nil {
		t.Fatalf("answer %d: %v", cell, err)
	}
}

func skirmish(t *testing.T, b *Battle, a board, bb board, hits int) {
	t.Helper()
	exchange(t, b, bob, alice, a, a.water()[0])
	exchange(t, b, alice, bob, bb, bb.water()[0])
	for _, cell := range a.ships()[:hits] {
		exchange(t, b, bob, alice, a, cell)
	}
}

func TestFullBattleWithProofs(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	if load(id).Shooter != 1 {
		t.Fatal("the captain who joins is online, so he fires first")
	}
	for _, cell := range a.ships() {
		testing.SetRealm(testing.NewUserRealm(bob))
		Fire(cross(cur), id, cell)
		testing.SetRealm(testing.NewUserRealm(alice))
		Answer(cross(cur), id, cell, true, a.salts[cell].String(), a.proof(cell), NoCell)
	}
	battle := load(id)
	if battle.Status != Revealing || battle.Winner != 1 {
		t.Fatalf("bob should await his reveal: status=%d winner=%d", battle.Status, battle.Winner)
	}
	cb, _ := captainOf(bob)
	if cb.XP != 0 {
		t.Fatal("no XP before the winner proves a legal fleet")
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	Reveal(cross(cur), id, b.cellsText(), b.saltsHex())
	if battle.Status != Finished || battle.Winner != 1 || battle.Reason != FleetSunk {
		t.Fatalf("bob should have won: status=%d winner=%d reason=%d", battle.Status, battle.Winner, battle.Reason)
	}
	ca, _ := captainOf(alice)
	if cb.Wins != 1 || cb.XP != FleetCells*XPHit+XPWin || ca.Losses != 1 || ca.XP != 0 {
		t.Fatalf("records wrong: bob wins=%d xp=%d, alice losses=%d xp=%d", cb.Wins, cb.XP, ca.Losses, ca.XP)
	}
	if Gold.BalanceOf(alice) != StartGold || Gold.BalanceOf(bob) != StartGold {
		t.Fatal("every captain starts with gold")
	}
	page := Render("battle/" + strconv.Itoa(id))
	for _, want := range []string{"Hits taken 20/20", "fleet legal", "data:image/svg+xml;base64,", "](" + home + ")", "](" + home + ":captain/" + bob.String() + ")"} {
		if !strings.Contains(page, want) {
			t.Fatalf("battle page lacks %q", want)
		}
	}
	index := Render("")
	if !strings.Contains(index, "]("+home+":battle/"+strconv.Itoa(id)+")") || !strings.Contains(index, "1 floors") {
		t.Fatal("index must link the battle and show the winner's tower")
	}
	if !strings.Contains(Render("captain/"+bob.String()), "Watchtower with 1 floors") {
		t.Fatal("captain page must draw the tower")
	}
}

func TestLyingAnswerIsRejected(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	Fire(cross(cur), id, 0)
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrLie.Error(), func() {
		Answer(cross(cur), id, 0, false, a.salts[0].String(), a.proof(0), NoCell)
	})
	uassert.AbortsWithMessage(t, cur, ErrHitKeepsTurn.Error(), func() {
		Answer(cross(cur), id, 0, true, a.salts[0].String(), a.proof(0), 50)
	})
	Answer(cross(cur), id, 0, true, a.salts[0].String(), a.proof(0), NoCell)
	if load(id).Shooter != 1 {
		t.Fatal("after a hit bob keeps the turn")
	}
}

func TestTurnsAndSeatsAreEnforced(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	uassert.AbortsWithMessage(t, cur, ErrOwnBattle.Error(), func() { JoinBattle(cross(cur), id, a.root(), "") })
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ErrNotWaiting.Error(), func() { JoinBattle(cross(cur), id, b.root(), "") })
	uassert.AbortsWithMessage(t, cur, ErrNotPlayer.Error(), func() { Fire(cross(cur), id, 5) })
	uassert.AbortsWithMessage(t, cur, ErrNotPlayer.Error(), func() { Resign(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrNotYourTurn.Error(), func() { Fire(cross(cur), id, 5) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrBadCell.Error(), func() { Fire(cross(cur), id, 100) })
	Fire(cross(cur), id, 99)
	uassert.AbortsWithMessage(t, cur, ErrNotYourTurn.Error(), func() { Fire(cross(cur), id, 98) })
	uassert.AbortsWithMessage(t, cur, ErrNoShot.Error(), func() {
		Answer(cross(cur), id, 99, false, a.salts[99].String(), a.proof(99), NoCell)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrWrongCell.Error(), func() {
		Answer(cross(cur), id, 98, false, a.salts[98].String(), a.proof(98), NoCell)
	})
	Answer(cross(cur), id, 99, false, a.salts[99].String(), a.proof(99), 0)
	testing.SetRealm(testing.NewUserRealm(bob))
	Answer(cross(cur), id, 0, false, b.salts[0].String(), b.proof(0), NoCell)
	uassert.AbortsWithMessage(t, cur, ErrShotTaken.Error(), func() { Fire(cross(cur), id, 99) })
	uassert.AbortsWithMessage(t, cur, ErrNoGame.Error(), func() { Fire(cross(cur), 99999999999, 1) })
}

func TestFleetRules(t *testing.T) {
	legal, _ := parseCells(fleet(0).cellsText())
	if err := validateFleet(legal); err != nil {
		t.Fatalf("legal fleet rejected: %v", err)
	}
	touching := append([]int{}, legal...)
	touching[60], touching[61] = 0, 1
	if validateFleet(touching) == nil {
		t.Fatal("ships that touch must be rejected")
	}
	short := append([]int{}, legal...)
	short[0] = 0
	if validateFleet(short) != ErrFleetCells {
		t.Fatal("a fleet with 19 cells must be rejected")
	}
	bent := make([]int, seabed.Cells)
	for _, i := range []int{0, 1, 11, 20, 21, 22, 26, 27, 28, 40, 41, 44, 45, 48, 49, 60, 62, 64, 66, 99} {
		bent[i] = 1
	}
	if validateFleet(bent) == nil {
		t.Fatal("a bent ship must be rejected")
	}
	long := make([]int, seabed.Cells)
	for _, i := range []int{0, 1, 2, 3, 4, 20, 21, 22, 26, 27, 40, 41, 44, 45, 48, 49, 60, 62, 64, 66} {
		long[i] = 1
	}
	if validateFleet(long) != ErrFleetLong {
		t.Fatal("a five-cell ship must be rejected")
	}
	if validateFleet(scattered().cells) != ErrFleetCount {
		t.Fatal("twenty single cells must be rejected")
	}
	if _, err := parseCells("01"); err != ErrFleetLetters {
		t.Fatal("short board string must fail")
	}
	if _, err := parseCells(strings.Repeat("2", seabed.Cells)); err != ErrFleetLetters {
		t.Fatal("letters other than 0 and 1 must fail")
	}
}

func TestCheaterWithIllegalFleetGetsNothing(cur realm, t *testing.T) {
	a, cheat := fleet(0), scattered()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(carol))
	JoinBattle(cross(cur), id, cheat.root(), "")
	b := load(id)
	for _, cell := range a.ships() {
		exchange(t, b, carol, alice, a, cell)
	}
	ca, _ := captainOf(alice)
	before := ca.XP
	Reveal(cross(cur), id, cheat.cellsText(), cheat.saltsHex())
	cc, _ := captainOf(carol)
	if b.Status != Finished || b.Winner != 0 || b.Reason != IllegalFleet {
		t.Fatalf("illegal fleet must hand the win to alice: status=%d winner=%d reason=%d", b.Status, b.Winner, b.Reason)
	}
	if cc.XP != 0 || cc.Wins != 0 || cc.Losses != 1 || ca.XP != before+XPWin {
		t.Fatalf("cheater must earn nothing: carol xp=%d wins=%d, alice xp gain=%d", cc.XP, cc.Wins, ca.XP-before)
	}
}

func TestInviteIsBoundToTheInvitedCaptain(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	nextID = inviteBattle - 1
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrBadInvite.Error(), func() { OpenBattle(cross(cur), a.root(), "abcd") })
	id := OpenBattle(cross(cur), a.root(), inviteKey)
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ErrBadInvite.Error(), func() { JoinBattle(cross(cur), id, b.root(), inviteForBob) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrBadInvite.Error(), func() { JoinBattle(cross(cur), id, b.root(), "") })
	JoinBattle(cross(cur), id, b.root(), inviteForBob)
	if load(id).Status != Playing {
		t.Fatal("the signed invite must seat bob")
	}
}

func TestEarlyExitIsNoContest(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	ca, _ := captainOf(alice)
	wins, xp := ca.Wins, ca.XP
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	Resign(cross(cur), id)
	battle := load(id)
	if battle.Status != Finished || battle.scored() || ca.Wins != wins || ca.XP != xp {
		t.Fatal("resigning before 20 answered shots must not score")
	}
	uassert.AbortsWithMessage(t, cur, ErrOver.Error(), func() { Resign(cross(cur), id) })
	uassert.AbortsWithMessage(t, cur, ErrOver.Error(), func() { ClaimTimeout(cross(cur), id) })
	if !strings.Contains(Render("battle/"+strconv.Itoa(id)), "no contest") {
		t.Fatal("page must call it a no contest")
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id2, b.root(), "")
	uassert.AbortsWithMessage(t, cur, ErrTooEarly.Error(), func() { ClaimTimeout(cross(cur), id2) })
	testing.SkipHeights(MoveTimeout + 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimTimeout(cross(cur), id2)
	if b2 := load(id2); b2.Winner != 0 || b2.Reason != TimedOut || b2.scored() || ca.Wins != wins {
		t.Fatal("an ambush timeout with no shots must not score")
	}
}

func TestConcessionStillNeedsAReveal(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	battle := load(id)
	skirmish(t, battle, a, b, 18)
	uassert.AbortsWithMessage(t, cur, ErrNotDecided.Error(), func() { Reveal(cross(cur), id, b.cellsText(), b.saltsHex()) })
	testing.SetRealm(testing.NewUserRealm(alice))
	Resign(cross(cur), id)
	if battle.Status != Revealing || battle.Winner != 1 || battle.Reason != Resigned {
		t.Fatalf("after 20 shots a resignation waits for the winner's reveal: status=%d", battle.Status)
	}
	cb, _ := captainOf(bob)
	ca, _ := captainOf(alice)
	wins, xp := cb.Wins, cb.XP
	Reveal(cross(cur), id, a.cellsText(), a.saltsHex())
	if battle.Status != Revealing || !battle.Sides[0].Revealed {
		t.Fatal("the loser may reveal, but it decides nothing")
	}
	uassert.AbortsWithMessage(t, cur, ErrRevealed.Error(), func() { Reveal(cross(cur), id, a.cellsText(), a.saltsHex()) })
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsWithMessage(t, cur, ErrNotPlayer.Error(), func() { Reveal(cross(cur), id, b.cellsText(), b.saltsHex()) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrBadReveal.Error(), func() { Reveal(cross(cur), id, b.cellsText(), a.saltsHex()) })
	lossesBefore := ca.Losses
	Reveal(cross(cur), id, b.cellsText(), b.saltsHex())
	if battle.Status != Finished || battle.Reason != Resigned || cb.Wins != wins+1 || cb.XP != xp+18*XPHit+XPWin || ca.Losses != lossesBefore+1 {
		t.Fatalf("a proven fleet keeps the win: status=%d reason=%d wins=%d xp gain=%d", battle.Status, battle.Reason, cb.Wins-wins, cb.XP-xp)
	}
}

func TestWinnerWhoHidesTheFleetLoses(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(10)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	battle := load(id)
	skirmish(t, battle, a, b, 18)
	must(battle.fire(bob, a.ships()[18], now()))
	testing.SkipHeights(MoveTimeout + 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimTimeout(cross(cur), id)
	if battle.Status != Revealing || battle.Winner != 1 || battle.Reason != TimedOut {
		t.Fatalf("alice stalled on an answer, bob leads pending his reveal: status=%d winner=%d", battle.Status, battle.Winner)
	}
	uassert.AbortsWithMessage(t, cur, ErrTooEarly.Error(), func() { ClaimTimeout(cross(cur), id) })
	cb, _ := captainOf(bob)
	ca, _ := captainOf(alice)
	bobXP, aliceXP, aliceWins := cb.XP, ca.XP, ca.Wins
	testing.SkipHeights(RevealTimeout + 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	ClaimTimeout(cross(cur), id)
	if battle.Status != Finished || battle.Winner != 0 || battle.Reason != RevealTimedOut {
		t.Fatalf("no reveal, the win flips: status=%d winner=%d reason=%d", battle.Status, battle.Winner, battle.Reason)
	}
	if cb.XP != bobXP || ca.XP != aliceXP+XPWin || ca.Wins != aliceWins+1 {
		t.Fatal("the captain who hid his fleet earns nothing, the other gets the win")
	}
}

func TestLobbyWithdrawAndExpiry(cur realm, t *testing.T) {
	a := fleet(0)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	Resign(cross(cur), id)
	if _, ok := find(id); ok {
		t.Fatal("a withdrawn battle is removed and its deposit released")
	}
	id2 := OpenBattle(cross(cur), a.root(), "")
	uassert.AbortsWithMessage(t, cur, ErrTooEarly.Error(), func() { ClaimTimeout(cross(cur), id2) })
	testing.SkipHeights(LobbyTimeout + 1)
	testing.SetRealm(testing.NewUserRealm(carol))
	ClaimTimeout(cross(cur), id2)
	if _, ok := find(id2); ok {
		t.Fatal("an expired open battle is removed")
	}
}

func TestRenderHandlesBadPaths(t *testing.T) {
	for _, path := range []string{"battle/0", "battle/-4", "battle/99999999999", "battle/x", "captain/nobody", "elsewhere"} {
		if !strings.Contains(Render(path), "# Not found") {
			t.Fatalf("%q must render Not found", path)
		}
	}
	if cellName(0) != "A1" || cellName(9) != "J1" || cellName(99) != "J10" {
		t.Fatal("cell names follow the board labels")
	}
}
