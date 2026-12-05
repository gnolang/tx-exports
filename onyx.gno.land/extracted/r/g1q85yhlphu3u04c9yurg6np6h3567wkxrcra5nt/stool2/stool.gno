// Package stool is a reservation board with a no-show deposit.
//
// A host opens a table: seats, a deposit in ugnot, and a round length in
// blocks. A guest books a seat in the next round and pays the deposit. The
// guest checks in during that round and gets the deposit back. A guest who
// does not check in forfeits it, and the forfeited deposits are split among
// the guests of the same round who did check in. The host takes the pot only
// if nobody checked in. A guest can book one seat per round.
//
// Rounds are height ranges: round r runs over [(r-1)*window, r*window). A
// booking is always for the round after the one that is running, so a guest
// always has that round's whole window to check in. Check-in is refused
// before the round starts and after it ends: being at the table early is not
// attendance.
//
// Every (table, round) keeps its coins at its own sub-realm address:
//
//	chain.DerivePkgSubAddr(pkgPath, "round/<table>/<round>")
//
// The address depends only on the table id and the round, so anyone can
// compute it off-chain, read its balance with a plain bank query, and check
// that it covers the deposits booked for that round. Realm state stores no
// balances.
package stool2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Capture the actual module path once, during package initialization.
var pkgPath = unsafe.CurrentRealm().PkgPath()

const (
	maxOpenTables = 8
	maxSeats      = 50
	maxWindow     = 1000000           // blocks; about 38 days at one block per 3.3s
	maxDeposit    = int64(1000000000) // 1000 GNOT per seat

	// keyWidth pads every AVL key to a fixed width longer than any int64
	// decimal, so lexicographic order stays numeric order for ids and rounds
	// of any size.
	keyWidth = 19
)

// Table is a recurring reservation offer from one host.
type Table struct {
	Host    address
	Name    string
	Seats   int
	Deposit int64 // ugnot per seat
	Window  int64 // blocks per round
	Open    bool
}

// Booking is one reserved seat.
type Booking struct {
	Table   int
	Guest   address
	Deposit int64
	Round   int64
	Checked bool
	Settled bool
}

var (
	tables    avl.Tree // pad(tableID) -> *Table
	books     avl.Tree // pad(bookingID) -> *Booking
	roundIdx  avl.Tree // pad(tableID)/pad(round)/pad(bookingID) -> bookingID
	occupancy avl.Tree // pad(tableID)/pad(round) -> int
	closed    avl.Tree // pad(tableID)/pad(round) -> bool
	openTbls  avl.Tree // pad(tableID) -> nil while open
	closedTbls avl.Tree // pad(tableID) -> nil after closure
	openRounds avl.Tree // pad(tableID)/pad(round) -> nil while unsettled
	settledRounds avl.Tree // pad(tableID)/pad(round) -> nil after settlement
	cancelled avl.Tree // pad(tableID)/pad(round) -> bool
	bookedBy  avl.Tree // pad(tableID)/pad(round)/address -> bookingID

	hostTables avl.Tree // host address -> open table count
	nextTable  int
	nextBook   int
)

// ---------------------------------------------------------------------------
// keys and addresses

func pad(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < keyWidth {
		s = "0" + s
	}
	return s
}

func roundKey(tableID int, round int64) string {
	return pad(int64(tableID)) + "/" + pad(round)
}

func roundPrefix(tableID int, round int64) string {
	return roundKey(tableID, round) + "/"
}

func roundSubpath(tableID int, round int64) string {
	return "round/" + strconv.Itoa(tableID) + "/" + strconv.FormatInt(round, 10)
}

// RoundAddress returns the escrow address of one table round. It equals
// chain.DerivePkgSubAddr(pkgPath, "round/<tableID>/<round>").
func RoundAddress(tableID int, round int64) address {
	return chain.DerivePkgSubAddr(pkgPath, roundSubpath(tableID, round))
}

// CurrentRound is the round that is running at the current height.
func CurrentRound(window int64) int64 {
	return runtime.ChainHeight()/window + 1
}

// RoundStart is the first height of a round: check-in opens here.
func RoundStart(round int64, window int64) int64 {
	return (round - 1) * window
}

// RoundDeadline is the first height after a round: check-in is closed and
// settlement opens.
func RoundDeadline(round int64, window int64) int64 {
	return round * window
}

// ---------------------------------------------------------------------------
// writes

// OpenTable offers seats. The caller becomes the host.
//
// deposit is the ugnot a guest pays per seat and gets back on check-in;
// window is the length of a round in blocks. deposit may be 0 (a free table
// still tracks no-shows, it just has nothing to forfeit).
func OpenTable(cur realm, name string, seats int, deposit int64, window int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only an EOA can open a table")
	}
	if name == "" {
		panic("name is required")
	}
	if len(name) > 64 {
		panic("name is too long")
	}
	if seats < 1 || seats > maxSeats {
		panic("seats must be between 1 and 50")
	}
	if deposit < 0 || deposit > maxDeposit {
		panic("deposit must be between 0 and 1000 GNOT")
	}
	if window < 1 || window > maxWindow {
		panic("window must be between 1 and 1000000 blocks")
	}
	host := cur.Previous().Address()
	n, _ := hostTables.Get(host.String()).(int)
	if n >= maxOpenTables {
		panic("each host may have at most " + strconv.Itoa(maxOpenTables) + " open tables")
	}
	hostTables.Set(host.String(), n+1)
	nextTable++
	tables.Set(pad(int64(nextTable)), &Table{
		Host:    host,
		Name:    name,
		Seats:   seats,
		Deposit: deposit,
		Window:  window,
		Open:    true,
	})
	openTbls.Set(pad(int64(nextTable)), nil)
	chain.Emit("TableOpened",
		"id", strconv.Itoa(nextTable),
		"host", cur.Previous().Address().String(),
		"seats", strconv.Itoa(seats),
		"deposit", strconv.FormatInt(deposit, 10),
		"window", strconv.FormatInt(window, 10))
	return nextTable
}

// CloseTable stops new bookings and cancels the next round. Every booking
// already made for that round is refunded in the same transaction, so a host
// cannot strand a guest's deposit by closing the table. A booking in the round
// that is already running keeps its commitment: the guest checks in or
// forfeits.
func CloseTable(cur realm, tableID int) {
	t := mustTable(tableID)
	if cur.Previous().Address() != t.Host {
		panic("only the host can close the table")
	}
	if !t.Open {
		panic("table is already closed")
	}
	t.Open = false
	openTbls.Remove(pad(int64(tableID)))
	closedTbls.Set(pad(int64(tableID)), nil)
	n := hostTables.Get(t.Host.String()).(int)
	if n == 1 {
		hostTables.Remove(t.Host.String())
	} else {
		hostTables.Set(t.Host.String(), n-1)
	}

	round := CurrentRound(t.Window) + 1
	ids := RoundBookings(tableID, round)
	for _, id := range ids {
		b := mustBooking(id)
		if b.Settled {
			continue
		}
		if b.Deposit > 0 {
			sendFromRound(cur, tableID, round, b.Guest, b.Deposit)
		}
		b.Settled = true
		bookedBy.Remove(roundPrefix(tableID, round) + b.Guest.String())
		chain.Emit("BookingRefunded",
			"id", strconv.Itoa(id),
			"table", strconv.Itoa(tableID),
			"round", strconv.FormatInt(round, 10),
			"guest", b.Guest.String(),
			"amount", strconv.FormatInt(b.Deposit, 10))
	}
	occupancy.Remove(roundKey(tableID, round))
	if len(ids) > 0 {
		cancelled.Set(roundKey(tableID, round), true)
		openRounds.Remove(roundKey(tableID, round))
		settledRounds.Set(roundKey(tableID, round), nil)
	}
	chain.Emit("TableClosed",
		"id", strconv.Itoa(tableID),
		"cancelled_round", strconv.FormatInt(round, 10),
		"refunds", strconv.Itoa(len(ids)))
}

// Book reserves one seat in the displayed next round and takes the deposit.
//
// The call must carry exactly the table's deposit, in ugnot. A guest can hold
// at most one booking per round: the second call aborts.
func Book(cur realm, tableID int, expectedRound ...int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only an EOA can book")
	}
	t := mustTable(tableID)
	if !t.Open {
		panic("table is closed")
	}
	sent := unsafe.OriginSend()
	if sent.AmountOf("ugnot") != t.Deposit || len(sent) > 1 || (len(sent) == 1 && sent[0].Denom != "ugnot") {
		panic("send exactly " + strconv.FormatInt(t.Deposit, 10) + "ugnot")
	}
	// Pin the round the client displayed; a delayed transaction must not
	// silently book a different sitting. Its whole window remains open.
	round := CurrentRound(t.Window) + 1
	if len(expectedRound) > 0 && expectedRound[0] != round {
		panic("stale booking round: displayed " + strconv.FormatInt(expectedRound[0], 10) + ", current " + strconv.FormatInt(round, 10))
	}
	openRounds.Set(roundKey(tableID, round), nil)
	guest := cur.Previous().Address()
	guestKey := roundPrefix(tableID, round) + guest.String()
	if bookedBy.Get(guestKey) != nil {
		panic("already booked this round")
	}
	key := roundKey(tableID, round)
	seat, _ := occupancy.Get(key).(int)
	if seat >= t.Seats {
		panic("no seats left in this round")
	}
	occupancy.Set(key, seat+1)

	nextBook++
	books.Set(pad(int64(nextBook)), &Booking{
		Table:   tableID,
		Guest:   guest,
		Deposit: t.Deposit,
		Round:   round,
	})
	roundIdx.Set(roundPrefix(tableID, round)+pad(int64(nextBook)), nextBook)
	bookedBy.Set(guestKey, nextBook)

	if t.Deposit > 0 {
		// Park the deposit at the round's own address so the round's
		// balance can be audited without trusting realm state.
		sub := cur.Sub(roundSubpath(tableID, round))
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), sub.Address(), chain.NewCoins(chain.NewCoin("ugnot", t.Deposit)))
	}
	chain.Emit("Booked",
		"id", strconv.Itoa(nextBook),
		"table", strconv.Itoa(tableID),
		"round", strconv.FormatInt(round, 10),
		"guest", cur.Previous().Address().String(),
		"deposit", strconv.FormatInt(t.Deposit, 10))
	return nextBook
}

// CheckIn marks the caller's booking as attending, during that booking's
// round only. The round must have started and must not have ended: a guest
// cannot prove attendance before the event, and a check-in after the round is
// a no-show.
func CheckIn(cur realm, bookingID int) {
	b := mustBooking(bookingID)
	if b.Settled {
		panic("booking already settled")
	}
	if cur.Previous().Address() != b.Guest {
		panic("only the guest can check in")
	}
	if b.Checked {
		panic("already checked in")
	}
	t := mustTable(b.Table)
	h := runtime.ChainHeight()
	start := RoundStart(b.Round, t.Window)
	if h < start {
		panic("round has not started; check-in opens at block " + strconv.FormatInt(start, 10))
	}
	if h >= RoundDeadline(b.Round, t.Window) {
		panic("check-in window is closed")
	}
	b.Checked = true
	chain.Emit("CheckedIn", "id", strconv.Itoa(bookingID), "table", strconv.Itoa(b.Table), "round", strconv.FormatInt(b.Round, 10), "height", strconv.FormatInt(h, 10))
}

// CloseRound settles one table round. Anyone may call it once the round has
// ended. Each checked-in guest gets the deposit back plus an equal share of the
// forfeited deposits; the host gets the pot when nobody checked in. A round
// cancelled by CloseTable is already refunded and cannot be settled again.
func CloseRound(cur realm, tableID int, round int64) {
	t := mustTable(tableID)
	if round < 1 {
		panic("invalid round")
	}
	if Cancelled(tableID, round) {
		panic("round was cancelled when the table closed; deposits were refunded")
	}
	if round >= CurrentRound(t.Window) {
		panic("round is still open")
	}
	ck := roundKey(tableID, round)
	if _, done := closed.Get(ck).(bool); done {
		panic("round already closed")
	}
	if occupancy.Get(ck) == nil {
		panic("no bookings to settle")
	}
	closed.Set(ck, true)

	addr := RoundAddress(tableID, round)
	prefix := roundPrefix(tableID, round)
	var winners []*Booking
	pot := int64(0)
	roundIdx.Iterate(prefix, prefix+"~", func(_ string, value any) bool {
		b := mustBooking(value.(int))
		if b.Settled {
			return false
		}
		if b.Checked {
			winners = append(winners, b)
		} else {
			pot += b.Deposit
		}
		return false
	})

	if len(winners) == 0 {
		if pot > 0 {
			sendFromRound(cur, tableID, round, t.Host, pot)
		}
	} else {
		share := pot / int64(len(winners))
		rem := pot % int64(len(winners))
		for i, b := range winners {
			amt := b.Deposit + share
			if i == 0 {
				amt += rem
			}
			if amt > 0 {
				sendFromRound(cur, tableID, round, b.Guest, amt)
			}
		}
	}
	roundIdx.Iterate(prefix, prefix+"~", func(_ string, value any) bool {
		b := mustBooking(value.(int))
		b.Settled = true
		bookedBy.Remove(roundPrefix(tableID, round) + b.Guest.String())
		return false
	})
	openRounds.Remove(ck)
	settledRounds.Set(ck, nil)
	occupancy.Remove(ck)
	chain.Emit("RoundClosed",
		"table", strconv.Itoa(tableID),
		"round", strconv.FormatInt(round, 10),
		"pot", strconv.FormatInt(pot, 10),
		"winners", strconv.Itoa(len(winners)),
		"escrow", addr.String())
}

func sendFromRound(cur realm, tableID int, round int64, to address, amount int64) {
	sub := cur.Sub(roundSubpath(tableID, round))
	b := banker.NewBanker(banker.BankerTypeRealmSend, sub)
	b.SendCoins(sub.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// ---------------------------------------------------------------------------
// reads

func mustTable(id int) *Table {
	v := tables.Get(pad(int64(id)))
	if v == nil {
		panic("no such table")
	}
	return v.(*Table)
}

func mustBooking(id int) *Booking {
	v := books.Get(pad(int64(id)))
	if v == nil {
		panic("no such booking")
	}
	return v.(*Booking)
}

// TableCount is the number of tables ever opened.
func TableCount() int { return tables.Size() }

// BookingCount is the number of bookings ever made.
func BookingCount() int { return books.Size() }

// GetTable returns one table. The bool is false for an unknown id.
func GetTable(id int) (Table, bool) {
	v := tables.Get(pad(int64(id)))
	if v == nil {
		return Table{}, false
	}
	return *v.(*Table), true
}

// BookingRound is the round a booking belongs to, for clients and demos.
func BookingRound(id int) int64 { return mustBooking(id).Round }

// BookingStatus reports the same outcome as the round page for one receipt.
func BookingStatus(id int) string {
	b := mustBooking(id)
	return roundResultFor(b.Table, b.Round).bookingStatus(id, b)
}

// TableDeposit is the exact ugnot a Book call must send for this table.
func TableDeposit(id int) int64 { return mustTable(id).Deposit }

// TableWindow is the block length used to compute the displayed next round.
func TableWindow(id int) int64 { return mustTable(id).Window }

// GetBooking returns one booking. The bool is false for an unknown id.
func GetBooking(id int) (Booking, bool) {
	v := books.Get(pad(int64(id)))
	if v == nil {
		return Booking{}, false
	}
	return *v.(*Booking), true
}

// EscrowBalance reads a round's escrow address with a plain bank read. It is
// the audit: the address is derived, so the balance is public chain state and
// not a number this realm reports about itself.
func EscrowBalance(tableID int, round int64) int64 {
	return banker.NewReadonlyBanker().GetCoin(RoundAddress(tableID, round), "ugnot")
}

// RoundBookings lists the booking ids of one table round, settled ones
// included: settlement keeps the row for audit.
func RoundBookings(tableID int, round int64) []int {
	prefix := roundPrefix(tableID, round)
	out := []int{}
	roundIdx.Iterate(prefix, prefix+"~", func(_ string, value any) bool {
		out = append(out, value.(int))
		return false
	})
	return out
}

// Cancelled reports whether CloseTable cancelled this round and refunded its
// bookings.
// UnsettledRounds lists booked rounds until settlement or refund.
func UnsettledRounds(tableID int) []int64 {
	out := []int64{}
	openRounds.Iterate(pad(int64(tableID))+"/", pad(int64(tableID))+"/~", func(key string, _ any) bool {
		out = append(out, parseInt(strings.Split(key, "/")[1]))
		return false
	})
	return out
}

func parseInt(s string) int64 {
	n, _ := strconv.ParseInt(s, 10, 64)
	return n
}

func Cancelled(tableID int, round int64) bool {
	_, ok := cancelled.Get(roundKey(tableID, round)).(bool)
	return ok
}
