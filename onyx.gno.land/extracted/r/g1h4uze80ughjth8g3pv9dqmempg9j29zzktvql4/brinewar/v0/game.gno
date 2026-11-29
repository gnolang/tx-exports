package brinewar

import (
	"errors"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
)

const (
	FleetCells = 20
	NoCell     = -1
)

type Status int

const (
	Waiting Status = iota
	Playing
	Finished
)

type Mark int8

const (
	Unknown Mark = iota
	Miss
	Hit
)

var (
	ErrNoGame      = errors.New("brinewar: no such battle")
	ErrNotWaiting  = errors.New("brinewar: battle is not open to join")
	ErrNotPlaying  = errors.New("brinewar: battle is not in progress")
	ErrOwnBattle   = errors.New("brinewar: you cannot join your own battle")
	ErrNotYourTurn = errors.New("brinewar: not your turn")
	ErrNotPlayer   = errors.New("brinewar: you are not in this battle")
	ErrShotTaken   = errors.New("brinewar: that cell was already fired at")
	ErrNoShot      = errors.New("brinewar: there is no shot to answer")
	ErrWrongCell   = errors.New("brinewar: answer is for another cell")
	ErrLie         = errors.New("brinewar: proof does not match the sealed board")
	ErrBadCell     = errors.New("brinewar: cell must be 0..99 or -1")
)

type Side struct {
	Captain address
	Root    seabed.Hash
	Marks   [seabed.Cells]Mark
	Hits    int
}

type Battle struct {
	ID      int
	Sides   [2]Side
	Status  Status
	Shooter int
	Pending int
	Shots   int
	Winner  int
}

func newBattle(id int, captain address, root seabed.Hash) *Battle {
	b := &Battle{ID: id, Status: Waiting, Pending: NoCell, Winner: -1}
	b.Sides[0] = Side{Captain: captain, Root: root}
	return b
}

func (b *Battle) seat(captain address) int {
	for i := range b.Sides {
		if b.Sides[i].Captain == captain {
			return i
		}
	}
	return -1
}

func (b *Battle) join(captain address, root seabed.Hash) error {
	if b.Status != Waiting {
		return ErrNotWaiting
	}
	if b.Sides[0].Captain == captain {
		return ErrOwnBattle
	}
	b.Sides[1] = Side{Captain: captain, Root: root}
	b.Status = Playing
	b.Shooter = 0
	return nil
}

func validCell(cell int) bool {
	return cell >= 0 && cell < seabed.Cells
}

func (b *Battle) fire(captain address, cell int) error {
	if b.Status != Playing {
		return ErrNotPlaying
	}
	seat := b.seat(captain)
	if seat < 0 {
		return ErrNotPlayer
	}
	if seat != b.Shooter || b.Pending != NoCell {
		return ErrNotYourTurn
	}
	if !validCell(cell) {
		return ErrBadCell
	}
	if b.Sides[1-seat].Marks[cell] != Unknown {
		return ErrShotTaken
	}
	b.Pending = cell
	return nil
}

func (b *Battle) answer(captain address, cell int, hit bool, salt seabed.Hash, proof []seabed.Hash) error {
	if b.Status != Playing {
		return ErrNotPlaying
	}
	seat := b.seat(captain)
	if seat < 0 {
		return ErrNotPlayer
	}
	if b.Pending == NoCell || seat == b.Shooter {
		return ErrNoShot
	}
	if cell != b.Pending {
		return ErrWrongCell
	}
	value := 0
	if hit {
		value = 1
	}
	target := &b.Sides[seat]
	if !seabed.Verify(target.Root, cell, value, salt, proof) {
		return ErrLie
	}
	b.Shots++
	b.Pending = NoCell
	if hit {
		target.Marks[cell] = Hit
		target.Hits++
		if target.Hits == FleetCells {
			b.Status = Finished
			b.Winner = b.Shooter
		}
		return nil
	}
	target.Marks[cell] = Miss
	b.Shooter = seat
	return nil
}
