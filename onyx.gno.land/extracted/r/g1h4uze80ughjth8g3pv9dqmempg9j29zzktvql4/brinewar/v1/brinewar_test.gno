package brinewar

import (
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
)

type board struct {
	cells []int
	salts []seabed.Hash
}

func fleet(offset int) board {
	c := make([]int, seabed.Cells)
	for _, i := range []int{0, 1, 2, 3, 20, 21, 22, 26, 27, 28, 40, 41, 44, 45, 48, 49, 60, 62, 64, 66} {
		c[(i+offset)%seabed.Cells] = 1
	}
	s := make([]seabed.Hash, seabed.Cells)
	for i := range s {
		s[i] = seabed.Hash(sha256.Sum256([]byte{byte(offset), byte(i)}))
	}
	return board{c, s}
}

func (b board) cellsText() string {
	out := make([]byte, seabed.Cells)
	for i, c := range b.cells {
		out[i] = byte('0' + c)
	}
	return string(out)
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



func TestFullBattleWithProofs(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(7)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")

	testing.SetRealm(testing.NewUserRealm(alice))
	Fire(cross(cur), id, 99)
	testing.SetRealm(testing.NewUserRealm(bob))
	Answer(cross(cur), id, 99, b.cells[99] == 1, b.salts[99].String(), b.proof(99), 50)
	battle := load(id)
	if battle.Shooter != 1 {
		t.Fatalf("a miss must hand the turn to bob, shooter=%d", battle.Shooter)
	}

	shotsAtBob := []int{}
	for i := 0; i < seabed.Cells; i++ {
		if b.cells[i] == 1 {
			shotsAtBob = append(shotsAtBob, i)
		}
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Answer(cross(cur), id, 50, a.cells[50] == 1, a.salts[50].String(), a.proof(50), shotsAtBob[0])
	for k := 0; k < len(shotsAtBob); k++ {
		next := NoCell
		if k+1 < len(shotsAtBob) {
			next = shotsAtBob[k+1]
		}
		testing.SetRealm(testing.NewUserRealm(bob))
		cell := shotsAtBob[k]
		Answer(cross(cur), id, cell, true, b.salts[cell].String(), b.proof(cell), NoCell)
		if next != NoCell {
			testing.SetRealm(testing.NewUserRealm(alice))
			Fire(cross(cur), id, next)
		}
	}
	battle = load(id)
	if battle.Status != Revealing || battle.Winner != 0 {
		t.Fatalf("alice should await her reveal: status=%d winner=%d", battle.Status, battle.Winner)
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, a.cellsText(), a.saltsHex())
	battle = load(id)
	if battle.Status != Finished || battle.Winner != 0 || battle.Reason != FleetSunk {
		t.Fatalf("alice should have won: status=%d winner=%d reason=%d", battle.Status, battle.Winner, battle.Reason)
	}
	ca, _ := captainOf(alice)
	if ca.Wins != 1 || ca.XP != 20*XPHit+XPWin {
		t.Fatalf("alice record wrong: wins=%d xp=%d", ca.Wins, ca.XP)
	}
	if Gold.BalanceOf(alice) != StartGold || Gold.BalanceOf(bob) != StartGold {
		t.Fatal("every captain starts with gold")
	}
	page := Render("battle/" + strconv.Itoa(id))
	if !strings.Contains(page, "Hits taken 20/20") || !strings.Contains(page, "fleet legal") || !strings.Contains(page, "data:image/svg+xml;base64,") {
		t.Fatal("battle page must show the result, the legal fleet and the boards")
	}
}

func TestLyingAnswerIsRejected(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(7)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	hitCell := 7
	testing.SetRealm(testing.NewUserRealm(alice))
	Fire(cross(cur), id, hitCell)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrLie.Error(), func() {
		Answer(cross(cur), id, hitCell, false, b.salts[hitCell].String(), b.proof(hitCell), 0)
	})
}

func TestTurnsAndSeatsAreEnforced(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(7)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	uassert.AbortsWithMessage(t, cur, ErrOwnBattle.Error(), func() { JoinBattle(cross(cur), id, a.root(), "") })
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	uassert.AbortsWithMessage(t, cur, ErrNotYourTurn.Error(), func() { Fire(cross(cur), id, 5) })
	testing.SetRealm(testing.NewUserRealm(alice))
	uassert.AbortsWithMessage(t, cur, ErrBadCell.Error(), func() { Fire(cross(cur), id, 100) })
	Fire(cross(cur), id, 5)
	uassert.AbortsWithMessage(t, cur, ErrNotYourTurn.Error(), func() { Fire(cross(cur), id, 6) })
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrWrongCell.Error(), func() {
		Answer(cross(cur), id, 6, false, b.salts[6].String(), b.proof(6), NoCell)
	})
}

func TestFleetRules(t *testing.T) {
	legal, _ := parseCells(fleet(0).cellsText())
	if err := validateFleet(legal); err != nil {
		t.Fatalf("legal fleet rejected: %v", err)
	}
	touching := append([]int{}, legal...)
	touching[60], touching[61] = 0, 1
	if validateFleet(touching) != ErrFleetShape && validateFleet(touching) != ErrFleetCount {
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
	if _, err := parseCells("01"); err != ErrFleetLetters {
		t.Fatal("short board string must fail")
	}
}

func TestIllegalFleetLosesAtReveal(cur realm, t *testing.T) {
	sparseCells := make([]int, seabed.Cells)
	for i := 0; i < FleetCells; i++ {
		sparseCells[i*5] = 1
	}
	sparse := board{sparseCells, fleet(3).salts}
	honest := fleet(7)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), sparse.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, honest.root(), "")
	targets := []int{}
	for i := 0; i < seabed.Cells; i++ {
		if honest.cells[i] == 1 {
			targets = append(targets, i)
		}
	}
	for k, cell := range targets {
		testing.SetRealm(testing.NewUserRealm(alice))
		Fire(cross(cur), id, cell)
		testing.SetRealm(testing.NewUserRealm(bob))
		Answer(cross(cur), id, cell, true, honest.salts[cell].String(), honest.proof(cell), NoCell)
		_ = k
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	Reveal(cross(cur), id, sparse.cellsText(), sparse.saltsHex())
	b := load(id)
	if b.Status != Finished || b.Winner != 1 || b.Reason != IllegalFleet {
		t.Fatalf("illegal fleet must hand the win to bob: status=%d winner=%d reason=%d", b.Status, b.Winner, b.Reason)
	}
}

func TestPrivateDuelNeedsTheSecret(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(7)
	secret := []byte("tavern-door-key-0123456789abcdef")
	sum := sha256.Sum256(secret)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), hex.EncodeToString(sum[:]))
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrBadInvite.Error(), func() {
		JoinBattle(cross(cur), id, b.root(), hex.EncodeToString([]byte("wrong")))
	})
	JoinBattle(cross(cur), id, b.root(), hex.EncodeToString(secret))
	if load(id).Status != Playing {
		t.Fatal("the right secret must open the duel")
	}
}

func TestTimeoutAndResign(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(7)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	testing.SetRealm(testing.NewUserRealm(alice))
	Fire(cross(cur), id, 9)
	uassert.AbortsWithMessage(t, cur, ErrTooEarly.Error(), func() { ClaimTimeout(cross(cur), id) })
	testing.SkipHeights(MoveTimeout + 1)
	ClaimTimeout(cross(cur), id)
	battle := load(id)
	if battle.Status != Finished || battle.Winner != 0 || battle.Reason != TimedOut {
		t.Fatalf("bob stalled, alice must win: status=%d winner=%d reason=%d", battle.Status, battle.Winner, battle.Reason)
	}

	testing.SetRealm(testing.NewUserRealm(alice))
	id2 := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id2, b.root(), "")
	Resign(cross(cur), id2)
	if b2 := load(id2); b2.Winner != 0 || b2.Reason != Resigned {
		t.Fatal("resigning hands the win to the rival")
	}
	uassert.AbortsWithMessage(t, cur, ErrOver.Error(), func() { Resign(cross(cur), id2) })
}

func TestHitKeepsTurn(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(7)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root(), "")
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root(), "")
	testing.SetRealm(testing.NewUserRealm(alice))
	Fire(cross(cur), id, 7)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, ErrHitKeepsTurn.Error(), func() {
		Answer(cross(cur), id, 7, true, b.salts[7].String(), b.proof(7), 50)
	})
	Answer(cross(cur), id, 7, true, b.salts[7].String(), b.proof(7), NoCell)
	if load(id).Shooter != 0 {
		t.Fatal("after a hit alice keeps the turn")
	}
}
