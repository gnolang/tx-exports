package brinewar

import (
	"crypto/sha256"
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
)

var (
	alice = address("g1qyqszqgpqyqszqgpqyqszqgpqyqszqgpvrzqng")
	bob   = address("g1yrsfqdpcyrsfqdpcyrsfqdpcyrsfqdpcm6gutz")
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
	id := OpenBattle(cross(cur), a.root())
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root())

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
	if battle.Status != Finished || battle.Winner != 0 {
		t.Fatalf("alice should have won: status=%d winner=%d", battle.Status, battle.Winner)
	}
	if !strings.Contains(Render(""), "finished") || !strings.Contains(Render("battle/1"), "hits taken 20/20") {
		t.Fatal("render must show the finished battle")
	}
}

func TestLyingAnswerIsRejected(cur realm, t *testing.T) {
	a, b := fleet(0), fleet(7)
	testing.SetRealm(testing.NewUserRealm(alice))
	id := OpenBattle(cross(cur), a.root())
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root())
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
	id := OpenBattle(cross(cur), a.root())
	uassert.AbortsWithMessage(t, cur, ErrOwnBattle.Error(), func() { JoinBattle(cross(cur), id, a.root()) })
	testing.SetRealm(testing.NewUserRealm(bob))
	JoinBattle(cross(cur), id, b.root())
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
