package nauarch

import (
	"crypto/ed25519"
	"errors"
	"strconv"

	seabed "gno.land/p/g1h4uze80ughjth8g3pv9dqmempg9j29zzktvql4/seabed/v0"
)

const (
	FleetCells    = 20
	NoCell        = -1
	NoSeat        = -1
	MoveTimeout   = 180
	RevealTimeout = 180
	LobbyTimeout  = MoveTimeout * 8
	ScoredShots   = 20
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

type Mark uint8

const (
	Unknown Mark = iota
	Miss
	Hit
)

var (
	ErrNoGame       = errors.New("nauarch: no such battle")
	ErrNotWaiting   = errors.New("nauarch: battle is not open to join")
	ErrNotPlaying   = errors.New("nauarch: battle is not in progress")
	ErrOwnBattle    = errors.New("nauarch: you cannot join your own battle")
	ErrNotYourTurn  = errors.New("nauarch: not your turn")
	ErrNotPlayer    = errors.New("nauarch: you are not in this battle")
	ErrShotTaken    = errors.New("nauarch: that cell was already fired at")
	ErrNoShot       = errors.New("nauarch: there is no shot to answer")
	ErrWrongCell    = errors.New("nauarch: answer is for another cell")
	ErrLie          = errors.New("nauarch: proof does not match the sealed board")
	ErrBadCell      = errors.New("nauarch: cell must be 0..99; only Answer takes -1, for no next shot")
	ErrHitKeepsTurn = errors.New("nauarch: a hit keeps the turn with the shooter, so no shot can follow it")
	ErrBadInvite    = errors.New("nauarch: invite key or signature is not valid for this captain")
	ErrNotDecided   = errors.New("nauarch: battle is not waiting for a reveal")
	ErrRevealed     = errors.New("nauarch: board already revealed")
	ErrBadReveal    = errors.New("nauarch: revealed board does not match the sealed root")
	ErrTooEarly     = errors.New("nauarch: deadline has not passed")
	ErrOver         = errors.New("nauarch: battle is already decided")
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
	ID        int
	Sides     [2]Side
	Status    Status
	Reason    Reason
	Shooter   int
	Pending   int
	Shots     int
	Winner    int
	Deadline  int64
	Invite    []byte
	Private   bool
	Opened    int64
	VsNauarch bool
	Tier      int
	Stake     int64
	Log       []byte
}

func newBattle(id int, captain address, root seabed.Hash, invite []byte, now int64) *Battle {
	b := &Battle{ID: id, Status: Waiting, Pending: NoCell, Winner: NoSeat, Invite: invite, Private: len(invite) > 0, Opened: now}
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

func inviteMessage(id int, captain address) []byte {
	return []byte("nauarch-invite:" + strconv.Itoa(id) + ":" + captain.String())
}

func (b *Battle) join(captain address, root seabed.Hash, signature []byte, now int64) error {
	if b.Status != Waiting {
		return ErrNotWaiting
	}
	if b.Sides[0].Captain == captain {
		return ErrOwnBattle
	}
	if b.VsNauarch && captain != nauarch {
		return ErrNauarchSeat
	}
	if b.Private && !ed25519.Verify(b.Invite, inviteMessage(b.ID, captain), signature) {
		return ErrBadInvite
	}
	b.Sides[1] = Side{Captain: captain, Root: root}
	b.Status = Playing
	b.Shooter = 1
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
	b.Log = append(b.Log, byte(cell), byte(b.Shooter)|byte(value)<<1)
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

func (b *Battle) concede(loser int, reason Reason, now int64) {
	b.Winner = 1 - loser
	b.Reason = reason
	if b.Shots < ScoredShots {
		b.Status = Finished
		return
	}
	b.Status = Revealing
	b.Deadline = now + RevealTimeout
}

func (b *Battle) scored() bool {
	return b.Status == Finished && b.Winner != NoSeat && b.Shots >= ScoredShots
}

func (b *Battle) disqualified() int {
	if b.Reason == IllegalFleet || b.Reason == RevealTimedOut {
		return 1 - b.Winner
	}
	return NoSeat
}

func (b *Battle) claimTimeout(now int64) (decided bool, err error) {
	switch b.Status {
	case Waiting:
		if now <= b.Opened+LobbyTimeout {
			return false, ErrTooEarly
		}
		b.Status = Cancelled
		b.Reason = Withdrawn
		return false, nil
	case Playing:
		if now <= b.Deadline {
			return false, ErrTooEarly
		}
		b.concede(b.late(), TimedOut, now)
		return b.Status == Finished, nil
	case Revealing:
		if now <= b.Deadline {
			return false, ErrTooEarly
		}
		b.Winner = 1 - b.Winner
		b.Status = Finished
		b.Reason = RevealTimedOut
		return true, nil
	default:
		return false, ErrOver
	}
}

func (b *Battle) resign(captain address, now int64) (decided bool, err error) {
	seat := b.seat(captain)
	if seat == NoSeat {
		return false, ErrNotPlayer
	}
	switch b.Status {
	case Waiting:
		b.Status = Cancelled
		b.Reason = Withdrawn
		return false, nil
	case Playing:
		b.concede(seat, Resigned, now)
		return b.Status == Finished, nil
	default:
		return false, ErrOver
	}
}
