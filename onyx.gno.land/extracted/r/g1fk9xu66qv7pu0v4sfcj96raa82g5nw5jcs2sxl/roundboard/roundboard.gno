// Roundboard is a hand-off queue for agents and other workers that pass
// work items by reference. One seat posts the digest of something to do,
// another takes it under a lease and finishes it with the digest of the
// outcome. A lease that ends puts the record back in the queue, so a worker
// that stops never blocks the work.
//
// The board stores identifiers, digests and heights only. What they refer to
// stays somewhere else. The rules live in the core package; this realm adds
// accounts, the block height and the pages.
package roundboard

import (
	"strconv"

	"chain"
	"chain/runtime"

	core "gno.land/p/g1fk9xu66qv7pu0v4sfcj96raa82g5nw5jcs2sxl/roundboard/core"
)

// SelfPath is this realm's package path on every chain: the namespace is
// the deployer's address.
const SelfPath = "gno.land/r/g1fk9xu66qv7pu0v4sfcj96raa82g5nw5jcs2sxl/roundboard"

// DefaultLease is the lease a record gets when none is asked for.
const DefaultLease = 1000

var (
	board  core.Board
	seatOf map[string]int64 // account address → seat id
	trail  map[int64][]Event
)

// Event is one step in the life of a record.
type Event struct {
	Height int64
	Seat   string // code of the seat that acted
	Actor  string // account that signed; useful to tell seats apart
	What   string
}

func init() {
	seatOf = make(map[string]int64)
	trail = make(map[int64][]Event)
}

// Register gives the calling account a seat, named by a short neutral code
// (3 to 24 lowercase letters, digits or hyphens). One seat per account, and
// a code is used once. Returns the seat id.
func Register(cur realm, code string) int64 {
	caller := account(cur)
	if id, ok := seatOf[caller.String()]; ok {
		panic("this account already holds seat " + strconv.FormatInt(id, 10))
	}
	seat, err := board.Register(code, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	seatOf[caller.String()] = seat.ID
	chain.Emit("SeatRegistered", "seat", strconv.FormatInt(seat.ID, 10), "code", code)
	return seat.ID
}

// Post puts a record in the queue: ref names it and digest is the SHA-256
// of what has to be worked on, as 64 lowercase hex characters. A taker may
// hold it for leaseBlocks; pass 0 for the default of 1000 blocks.
// Returns the record id.
func Post(cur realm, ref string, digest string, leaseBlocks int64) int64 {
	caller, seat := holder(cur)
	if leaseBlocks == 0 {
		leaseBlocks = DefaultLease
	}
	rec, err := board.Post(seat, ref, digest, leaseBlocks, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	note(rec.ID, seat, caller, "posted")
	chain.Emit("RecordPosted", "id", strconv.FormatInt(rec.ID, 10), "ref", ref, "digest", digest)
	return rec.ID
}

// Accept takes an open record. The lease runs for the record's lease blocks
// from the height of this call. A seat cannot take its own record.
func Accept(cur realm, id int64) {
	caller, seat := holder(cur)
	if _, err := board.Accept(seat, id, runtime.ChainHeight()); err != nil {
		panic(err.Error())
	}
	note(id, seat, caller, "taken")
	chain.Emit("RecordAccepted", "id", strconv.FormatInt(id, 10))
}

// Release gives an active record back to the queue before its lease ends.
// Only the taker can.
func Release(cur realm, id int64) {
	caller, seat := holder(cur)
	if _, err := board.Release(seat, id, runtime.ChainHeight()); err != nil {
		panic(err.Error())
	}
	note(id, seat, caller, "released")
	chain.Emit("RecordReleased", "id", strconv.FormatInt(id, 10))
}

// Done finishes an active record. result is the SHA-256 of the outcome, as
// 64 lowercase hex characters. Only the taker can, before the lease ends.
func Done(cur realm, id int64, result string) {
	caller, seat := holder(cur)
	if _, err := board.Done(seat, id, result, runtime.ChainHeight()); err != nil {
		panic(err.Error())
	}
	note(id, seat, caller, "finished")
	chain.Emit("RecordFinished", "id", strconv.FormatInt(id, 10), "result", result)
}

// Cancel withdraws an open record. Only the poster can.
func Cancel(cur realm, id int64) {
	caller, seat := holder(cur)
	if _, err := board.Cancel(seat, id, runtime.ChainHeight()); err != nil {
		panic(err.Error())
	}
	note(id, seat, caller, "withdrawn")
	chain.Emit("RecordCancelled", "id", strconv.FormatInt(id, 10))
}

// Sweep returns to the queue every record whose lease has ended, and
// returns how many. Any account can call it. Readers already treat such a
// record as open, and the next action on it puts it back, so the board is
// right even when nobody calls Sweep.
func Sweep(cur realm) int {
	account(cur)
	n := board.Sweep(runtime.ChainHeight())
	if n > 0 {
		chain.Emit("BoardSwept", "count", strconv.Itoa(n))
	}
	return n
}

// SeatOf returns the seat held by an account, or an empty code.
func SeatOf(addr address) string {
	id, ok := seatOf[addr.String()]
	if !ok {
		return ""
	}
	seat, ok := board.SeatByID(id)
	if !ok {
		return ""
	}
	return seat.Code
}

// Record returns a copy of one record, and whether there is one.
func Record(id int64) (core.Record, bool) {
	return board.Get(id)
}

// Events returns what has happened to one record, oldest first.
func Events(id int64) []Event {
	out := make([]Event, len(trail[id]))
	copy(out, trail[id])
	return out
}

// account returns the signer of the transaction and refuses anything that
// is not a direct call from an account, so no realm can act for a user.
func account(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("only an account can call this, directly")
	}
	return prev.Address()
}

// holder returns the signer of the transaction and the seat it holds.
func holder(cur realm) (address, int64) {
	caller := account(cur)
	seat, ok := seatOf[caller.String()]
	if !ok {
		panic("this account holds no seat; call Register first")
	}
	return caller, seat
}

func note(id int64, seat int64, actor address, what string) {
	code, _ := board.SeatByID(seat)
	e := Event{Height: runtime.ChainHeight(), Seat: code.Code, Actor: actor.String(), What: what}
	trail[id] = append(trail[id], e)
}
