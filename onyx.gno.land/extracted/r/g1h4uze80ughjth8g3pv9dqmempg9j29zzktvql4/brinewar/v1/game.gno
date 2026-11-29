package brinewar

import (
	"crypto/sha256"
	"errors"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
)

const (
	FleetCells    = 20
	NoCell        = -1
	NoSeat        = -1
	MoveTimeout   = 180
	RevealTimeout = 180
)

type Status int

const (
	Waiting Status = iota
	Playing
	Revealing
	Finished
	Cancelled
)

type Reason int

const (
	Undecided Reason = iota
	FleetSunk
	TimedOut
	RevealTimedOut
	IllegalFleet
	Resigned
	Withdrawn
)

type Mark int8

const (
	Unknown Mark = iota
	Miss
	Hit
)

var (
	ErrNoGame       = errors.New("brinewar: no such battle")
	ErrNotWaiting   = errors.New("brinewar: battle is not open to join")
	ErrNotPlaying   = errors.New("brinewar: battle is not in progress")
	ErrOwnBattle    = errors.New("brinewar: you cannot join your own battle")
	ErrNotYourTurn  = errors.New("brinewar: not your turn")
	ErrNotPlayer    = errors.New("brinewar: you are not in this battle")
	ErrShotTaken    = errors.New("brinewar: that cell was already fired at")
	ErrNoShot       = errors.New("brinewar: there is no shot to answer")
	ErrWrongCell    = errors.New("brinewar: answer is for another cell")
	ErrLie          = errors.New("brinewar: proof does not match the sealed board")
	ErrBadCell      = errors.New("brinewar: cell must be 0..99 or -1")
	ErrHitKeepsTurn = errors.New("brinewar: a hit keeps the turn with the shooter, so no shot can follow it")
	ErrBadInvite    = errors.New("brinewar: invite secret does not match")
	ErrNotDecided   = errors.New("brinewar: battle is not waiting for a reveal")
	ErrRevealed     = errors.New("brinewar: board already revealed")
	ErrBadReveal    = errors.New("brinewar: revealed board does not match the sealed root")
	ErrTooEarly     = errors.New("brinewar: deadline has not passed")
	ErrOver         = errors.New("brinewar: battle is already decided")
	ErrNotCreator   = errors.New("brinewar: only the captain who opened the battle can withdraw it")
)

type Side struct {
	Captain  address
	Root     seabed.Hash
	Marks    [seabed.Cells]Mark
	Hits     int
	Revealed bool
	Fleet    string
	Valid    bool
}

type Battle struct {
	ID       int
	Sides    [2]Side
	Status   Status
	Reason   Reason
	Shooter  int
	Pending  int
	Shots    int
	Winner   int
	Deadline int64
	Invite   seabed.Hash
	Private  bool
	Opened   int64
}

func newBattle(id int, captain address, root seabed.Hash, invite seabed.Hash, private bool, now int64) *Battle {
	b := &Battle{ID: id, Status: Waiting, Pending: NoCell, Winner: NoSeat, Invite: invite, Private: private, Opened: now}
	b.Sides[0] = Side{Captain: captain, Root: root}
	return b
}

func (b *Battle) seat(captain address) int {
	for i := range b.Sides {
		if b.Sides[i].Captain == captain {
			return i
		}
	}
	return NoSeat
}

func (b *Battle) join(captain address, root seabed.Hash, secret []byte, now int64) error {
	if b.Status != Waiting {
		return ErrNotWaiting
	}
	if b.Sides[0].Captain == captain {
		return ErrOwnBattle
	}
	if b.Private && seabed.Hash(sha256.Sum256(secret)) != b.Invite {
		return ErrBadInvite
	}
	b.Sides[1] = Side{Captain: captain, Root: root}
	b.Status = Playing
	b.Shooter = 0
	b.Deadline = now + MoveTimeout
	return nil
}

func validCell(cell int) bool {
	return cell >= 0 && cell < seabed.Cells
}

func (b *Battle) fire(captain address, cell int, now int64) error {
	if b.Status != Playing {
		return ErrNotPlaying
	}
	seat := b.seat(captain)
	if seat == NoSeat {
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
	b.Deadline = now + MoveTimeout
	return nil
}

func (b *Battle) answer(captain address, cell int, hit bool, salt seabed.Hash, proof []seabed.Hash, now int64) error {
	if b.Status != Playing {
		return ErrNotPlaying
	}
	seat := b.seat(captain)
	if seat == NoSeat {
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
	b.Deadline = now + MoveTimeout
	if !hit {
		target.Marks[cell] = Miss
		b.Shooter = seat
		return nil
	}
	target.Marks[cell] = Hit
	target.Hits++
	if target.Hits == FleetCells {
		b.Status = Revealing
		b.Reason = FleetSunk
		b.Winner = b.Shooter
		b.Deadline = now + RevealTimeout
	}
	return nil
}

func (b *Battle) consistent(seat int, cells []int) bool {
	marks := b.Sides[seat].Marks
	for i := 0; i < seabed.Cells; i++ {
		if marks[i] == Hit && cells[i] != 1 {
			return false
		}
		if marks[i] == Miss && cells[i] != 0 {
			return false
		}
	}
	return true
}

func (b *Battle) reveal(captain address, cells []int, salts []seabed.Hash) (decided bool, err error) {
	if b.Status != Revealing && b.Status != Finished {
		return false, ErrNotDecided
	}
	seat := b.seat(captain)
	if seat == NoSeat {
		return false, ErrNotPlayer
	}
	side := &b.Sides[seat]
	if side.Revealed {
		return false, ErrRevealed
	}
	if seabed.BoardRoot(cells, salts) != side.Root {
		return false, ErrBadReveal
	}
	valid := b.consistent(seat, cells) && validateFleet(cells) == nil
	side.Revealed = true
	side.Valid = valid
	side.Fleet = fleetString(cells)
	if b.Status != Revealing || b.Winner != seat {
		return false, nil
	}
	b.Status = Finished
	if !valid {
		b.Winner = 1 - seat
		b.Reason = IllegalFleet
	}
	return true, nil
}

func fleetString(cells []int) string {
	out := make([]byte, len(cells))
	for i, c := range cells {
		out[i] = byte('0' + c)
	}
	return string(out)
}

func (b *Battle) late() int {
	if b.Pending != NoCell {
		return 1 - b.Shooter
	}
	return b.Shooter
}

func (b *Battle) claimTimeout(now int64) error {
	if now <= b.Deadline && b.Status != Waiting {
		return ErrTooEarly
	}
	switch b.Status {
	case Waiting:
		if now <= b.Opened+MoveTimeout*8 {
			return ErrTooEarly
		}
		b.Status = Cancelled
		b.Reason = Withdrawn
	case Playing:
		b.Winner = 1 - b.late()
		b.Status = Finished
		b.Reason = TimedOut
	case Revealing:
		b.Winner = 1 - b.Winner
		b.Status = Finished
		b.Reason = RevealTimedOut
	default:
		return ErrOver
	}
	return nil
}

func (b *Battle) resign(captain address) error {
	seat := b.seat(captain)
	if seat == NoSeat {
		return ErrNotPlayer
	}
	switch b.Status {
	case Waiting:
		b.Status = Cancelled
		b.Reason = Withdrawn
	case Playing:
		b.Winner = 1 - seat
		b.Status = Finished
		b.Reason = Resigned
	default:
		return ErrOver
	}
	return nil
}
