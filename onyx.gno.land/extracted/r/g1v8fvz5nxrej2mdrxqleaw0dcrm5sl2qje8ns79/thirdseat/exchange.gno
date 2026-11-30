// Package thirdseat runs workshop boards. A seat number identifies the
// workshop allocation. Its owner can change only through a consented ring.
package thirdseat

import (
	"strconv"
	"strings"
	"unicode"

	"gno.land/p/g1v8fvz5nxrej2mdrxqleaw0dcrm5sl2qje8ns79/seatcycle"
)

type ticket struct {
	label string
	holder address
	want int
	revision uint64
	redeemed bool
	doorReference string
}

type boardState struct {
	title string
	organizer address
	status string
	seats []ticket
	settlements uint64
	lastRoute string
}

var boards = make(map[uint64]*boardState)
var count uint64

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("invalid caller frame")
	}
	return cur.Previous().Address()
}

func name(text string) string {
	text = strings.TrimSpace(text)
	if len(text) == 0 || len(text) > 80 {
		panic("name must contain 1 to 80 bytes")
	}
	for _, r := range text {
		if !(unicode.IsLetter(r) || unicode.IsDigit(r) || strings.ContainsRune(" -'.,&()", r)) {
			panic("unsupported character in name")
		}
	}
	return text
}

func lookup(id uint64) *boardState {
	b := boards[id]
	if b == nil {
		panic("unknown board")
	}
	return b
}

func (b *boardState) ticket(id int) *ticket {
	if id < 1 || id > len(b.seats) {
		panic("unknown seat")
	}
	return &b.seats[id-1]
}

func (b *boardState) admin(actor address) {
	if b.organizer != actor {
		panic("organizer required")
	}
}

func (b *boardState) requireOpen() {
	if b.status != "open" {
		panic("board must be open")
	}
}

func (b *boardState) holder(actor address, id int) *ticket {
	s := b.ticket(id)
	if s.holder != actor {
		panic("current seat holder required")
	}
	if s.redeemed {
		panic("seat already checked in")
	}
	return s
}

// CreateBoard starts an empty draft and returns its permanent board number.
func CreateBoard(cur realm, title string) uint64 {
	actor := caller(cur)
	checked := name(title)
	count++
	boards[count] = &boardState{title: checked, organizer: actor, status: "draft"}
	return count
}

// AddSeat allocates one workshop seat to a wallet before the roster opens.
func AddSeat(cur realm, board uint64, label string, holder address) int {
	b := lookup(board)
	b.admin(caller(cur))
	if b.status != "draft" {
		panic("roster is sealed")
	}
	if len(b.seats) >= seatcycle.MaxSeats || !holder.IsValid() {
		panic("invalid holder or board full")
	}
	for _, s := range b.seats {
		if s.holder == holder {
			panic("holder already has a seat")
		}
	}
	b.seats = append(b.seats, ticket{label: name(label), holder: holder})
	return len(b.seats)
}

// OpenBoard permanently seals the initial allocations and enables exchange.
func OpenBoard(cur realm, board uint64) {
	b := lookup(board)
	b.admin(caller(cur))
	if b.status != "draft" || len(b.seats) < 2 {
		panic("opening requires a draft with two or more seats")
	}
	b.status = "open"
}

// Offer authorizes the holder's seat in return for one exact destination.
func Offer(cur realm, board uint64, seat, want int) {
	b := lookup(board)
	b.requireOpen()
	s := b.holder(caller(cur), seat)
	dest := b.ticket(want)
	if seat == want || dest.redeemed {
		panic("destination unavailable")
	}
	s.want = want
	s.revision++
}

func Withdraw(cur realm, board uint64, seat int) {
	b := lookup(board)
	b.requireOpen()
	s := b.holder(caller(cur), seat)
	if s.want == 0 {
		panic("no active offer")
	}
	s.want = 0
	s.revision++
}

func numbers(csv string) []uint64 {
	// Bound the work before splitting attacker-controlled input.
	if len(csv) == 0 || len(csv) > seatcycle.MaxSeats*21 {
		panic("invalid number list")
	}
	parts := strings.Split(csv, ",")
	if len(parts) > seatcycle.MaxSeats {
		panic("too many entries")
	}
	out := make([]uint64, len(parts))
	for i, part := range parts {
		n, err := strconv.ParseUint(part, 10, 64)
		if err != nil || strconv.FormatUint(n, 10) != part {
			panic("expected comma-separated decimal numbers")
		}
		out[i] = n
	}
	return out
}

// Settle accepts e.g. route "1,2,3" with revisions "1,1,1". Anyone can
// relay the proposal. The realm reads every approval before changing owners.
func Settle(cur realm, board uint64, route, revisions string) {
	caller(cur)
	b := lookup(board)
	b.requireOpen()
	ids := numbers(route)
	order := make([]int, len(ids))
	for i, id := range ids {
		if id < 1 || id > uint64(len(b.seats)) {
			panic("unknown seat")
		}
		order[i] = int(id)
	}
	seats := make([]seatcycle.Preference, len(b.seats))
	for i, s := range b.seats {
		seats[i] = seatcycle.Preference{Wanted: s.want, Revision: s.revision, Redeemed: s.redeemed}
	}
	if reason := seatcycle.Check(seats, order, numbers(revisions)); reason != "" {
		panic(reason)
	}
	// Carry the previous holder forward so all reads precede overwrites.
	carried := b.ticket(order[len(order)-1]).holder
	for _, id := range order {
		s := b.ticket(id)
		previous := s.holder
		s.holder = carried
		s.want = 0
		s.revision++
		carried = previous
	}
	b.settlements++
	b.lastRoute = route
}

// CloseBoard ends exchange. The final holders retain the right to check in.
func CloseBoard(cur realm, board uint64) {
	b := lookup(board)
	b.admin(caller(cur))
	b.requireOpen()
	b.status = "closed"
}

// Redeem is called by the current holder at the door. The ticket is then
// spent and can never change owners or be redeemed a second time.
func Redeem(cur realm, board uint64, seat int) {
	redeem(caller(cur), board, seat, "")
}

// RedeemAt binds a holder's single redemption to a fresh 128-bit challenge
// displayed at a venue station. A station compares the final on-chain value
// with the reference it generated locally.
func RedeemAt(cur realm, board uint64, seat int, reference string) {
	if len(reference) != 32 {
		panic("expected a 32-character lowercase hex door reference")
	}
	for _, c := range reference {
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			panic("expected a 32-character lowercase hex door reference")
		}
	}
	redeem(caller(cur), board, seat, reference)
}

func redeem(actor address, board uint64, seat int, reference string) {
	b := lookup(board)
	if b.status == "draft" {
		panic("roster has not opened")
	}
	s := b.holder(actor, seat)
	s.want = 0
	s.redeemed = true
	s.doorReference = reference
	s.revision++
}

func BoardCount() uint64 { return count }
func Status(board uint64) string { return lookup(board).status }
func SeatCount(board uint64) int { return len(lookup(board).seats) }
func Label(board uint64, seat int) string { return lookup(board).ticket(seat).label }
func Owner(board uint64, seat int) address { return lookup(board).ticket(seat).holder }
func IsRedeemed(board uint64, seat int) bool { return lookup(board).ticket(seat).redeemed }
func DoorReference(board uint64, seat int) string { return lookup(board).ticket(seat).doorReference }
func Revision(board uint64, seat int) uint64 { return lookup(board).ticket(seat).revision }
func Wanted(board uint64, seat int) int { return lookup(board).ticket(seat).want }
