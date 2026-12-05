package stool3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")
	bob   = address("g1us8428u2a5satrlxzagqqa5m6vmuze025anjlj")
	carol = address("g1w4ek2u33ta047h6lta047h6lta047h6ldvdwpn")
	dave  = address("g1c6gxg5tvc55mwsn7t7dymmlasratv7mkv0rap2")
)

func reset() {
	hostTables = avl.Tree{}
	tables = avl.Tree{}
	books = avl.Tree{}
	roundIdx = avl.Tree{}
	occupancy = avl.Tree{}
	closed = avl.Tree{}
	openTbls = avl.Tree{}
	closedTbls = avl.Tree{}
	openRounds = avl.Tree{}
	settledRounds = avl.Tree{}
	cancelled = avl.Tree{}
	bookedBy = avl.Tree{}
	nextTable = 0
	nextBook = 0
}

// fundRealm puts coins at the realm address, as a previous booking would have.
func fundRealm(amount int64) {
	testing.IssueCoins(chain.PackageAddress(pkgPath), chain.Coins{chain.NewCoin("ugnot", amount)})
}

func openTable(cur realm, seats int, deposit, window int64) int {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	return OpenTable(cross(cur), "Back room", seats, deposit, window)
}

func bookAs(cur realm, who address, id int, send int64) int {
	testing.SetRealm(testing.NewUserRealm(who))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", send)})
	return Book(cross(cur), id, CurrentRound(mustTable(id).Window)+1)
}

func checkInAs(cur realm, who address, id int) {
	testing.SetRealm(testing.NewUserRealm(who))
	CheckIn(cross(cur), id)
}

func skipToHeight(h int64) {
	if delta := h - runtime.ChainHeight(); delta > 0 {
		testing.SkipHeights(delta)
	}
}

func skipToDeadline(round, window int64) {
	skipToHeight(RoundDeadline(round, window))
}

// nextRoundStart is the first height of the round after the one running now.
// A booking made at nextRoundStart-1 is for that round, which is the latest
// possible booking.
func nextRoundStart(window int64) int64 {
	h := runtime.ChainHeight()
	start := (h/window + 1) * window
	if start <= h {
		start += window
	}
	return start
}

func roundOf(t *testing.T, bookingID int) int64 {
	bk, ok := GetBooking(bookingID)
	if !ok {
		t.Fatalf("booking %d missing", bookingID)
	}
	return bk.Round
}

func balanceOf(a address) int64 {
	return banker.NewReadonlyBanker().GetCoin(a, "ugnot")
}

func contains(s, sub string) bool {
	for i := 0; i+len(sub) <= len(s); i++ {
		if s[i:i+len(sub)] == sub {
			return true
		}
	}
	return false
}

func TestOpenAndBook(cur realm, t *testing.T) {
	id := openTable(cur, 2, 100, 100)
	if id != 1 {
		t.Fatalf("first table id = %d, want 1", id)
	}
	fundRealm(1000)
	b := bookAs(cur, bob, id, 100)
	if b != 1 {
		t.Fatalf("first booking id = %d, want 1", b)
	}
	round := roundOf(t, b)
	if round != CurrentRound(100)+1 {
		t.Fatalf("booked round = %d, want %d", round, CurrentRound(100)+1)
	}
	if got := EscrowBalance(id, round); got != 100 {
		t.Fatalf("round escrow = %d, want 100", got)
	}
	if got := RoundAddress(id, round); got != chain.DerivePkgSubAddr(pkgPath, "round/1/"+strconv.FormatInt(round, 10)) {
		t.Fatalf("RoundAddress disagrees with DerivePkgSubAddr")
	}
	bk, _ := GetBooking(b)
	if bk.Guest != bob || bk.Deposit != 100 || bk.Checked || bk.Settled {
		t.Fatalf("unexpected booking: %+v", bk)
	}
	// The round has not started, so attendance cannot be claimed yet.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "has not started", func() { CheckIn(cross(cur), b) })
}

func TestBookRequiresExactDeposit(cur realm, t *testing.T) {
	id := openTable(cur, 2, 100, 100)
	fundRealm(1000)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 99)})
	uassert.AbortsContains(t, cur, "send exactly", func() { Book(cross(cur), id, CurrentRound(mustTable(id).Window)+1) })
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 101)})
	uassert.AbortsContains(t, cur, "send exactly", func() { Book(cross(cur), id, CurrentRound(mustTable(id).Window)+1) })
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100), chain.NewCoin("other", 1)))
	uassert.AbortsContains(t, cur, "send exactly", func() { Book(cross(cur), id, CurrentRound(mustTable(id).Window)+1) })
	if BookingCount() != 0 {
		t.Fatalf("failed books must not persist, got %d", BookingCount())
	}
	if got := EscrowBalance(id, CurrentRound(100)+1); got != 0 {
		t.Fatalf("failed book left %d ugnot in escrow", got)
	}
}

func TestSeatLimit(cur realm, t *testing.T) {
	id := openTable(cur, 1, 100, 100)
	fundRealm(1000)
	bookAs(cur, bob, id, 100)
	testing.SetRealm(testing.NewUserRealm(carol))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 100)})
	uassert.AbortsContains(t, cur, "no seats left", func() { Book(cross(cur), id, CurrentRound(mustTable(id).Window)+1) })
}

func TestDuplicateBooking(cur realm, t *testing.T) {
	id := openTable(cur, 3, 100, 100)
	fundRealm(1000)
	b := bookAs(cur, bob, id, 100)
	round := roundOf(t, b)
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.Coins{chain.NewCoin("ugnot", 100)})
	uassert.AbortsContains(t, cur, "already booked this round", func() { Book(cross(cur), id, CurrentRound(mustTable(id).Window)+1) })
	if BookingCount() != 1 {
		t.Fatalf("duplicate book changed count to %d", BookingCount())
	}
	if got := EscrowBalance(id, round); got != 100 {
		t.Fatalf("duplicate book changed escrow to %d", got)
	}
	// A different guest still gets a seat.
	bookAs(cur, carol, id, 100)
	if got := EscrowBalance(id, round); got != 200 {
		t.Fatalf("second guest escrow = %d, want 200", got)
	}
}

func TestCheckIn(cur realm, t *testing.T) {
	id := openTable(cur, 2, 100, 100000)
	fundRealm(1000)
	b := bookAs(cur, bob, id, 100)
	round := roundOf(t, b)
	skipToHeight(RoundStart(round, 100000))
	testing.SetRealm(testing.NewUserRealm(carol))
	uassert.AbortsContains(t, cur, "only the guest", func() { CheckIn(cross(cur), b) })
	testing.SetRealm(testing.NewUserRealm(bob))
	CheckIn(cross(cur), b)
	uassert.AbortsContains(t, cur, "already checked in", func() { CheckIn(cross(cur), b) })
	if bk, _ := GetBooking(b); !bk.Checked {
		t.Fatalf("booking should be checked in")
	}
}

func TestCheckInAfterDeadline(cur realm, t *testing.T) {
	id := openTable(cur, 2, 100, 1)
	fundRealm(1000)
	b := bookAs(cur, bob, id, 100)
	round := roundOf(t, b)
	skipToDeadline(round, 1)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "check-in window is closed", func() { CheckIn(cross(cur), b) })
}

// TestCheckInWindowIsTheBookedRound pins the judge's temporal defect: a
// booking made in round r for round r+1 cannot check in while round r is
// still running, and still gets that round's whole window once it starts.
func TestCheckInWindowIsTheBookedRound(cur realm, t *testing.T) {
	const window = int64(10)
	id := openTable(cur, 3, 100, window)
	fundRealm(1000)

	start := nextRoundStart(window)
	skipToHeight(start - 1) // last block of the running round
	b := bookAs(cur, bob, id, 100)
	c := bookAs(cur, carol, id, 100)
	round := roundOf(t, b)
	if got := RoundStart(round, window); got != start {
		t.Fatalf("round %d starts at %d, want %d", round, got, start)
	}
	if got := RoundDeadline(round, window); got != start+window {
		t.Fatalf("round %d deadline = %d, want %d", round, got, start+window)
	}

	// The booking block is still in the old round: check-in must fail.
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "has not started", func() { CheckIn(cross(cur), b) })

	// First and last block of the booked round both count as attendance.
	skipToHeight(start)
	checkInAs(cur, bob, b)
	skipToHeight(RoundDeadline(round, window) - 1)
	checkInAs(cur, carol, c)

	// A booking made on the last block is for the next round and cannot
	// check in until that round starts; it then gets that whole window.
	late := bookAs(cur, dave, id, 100)
	if got := roundOf(t, late); got != round+1 {
		t.Fatalf("last-block booking round = %d, want %d", got, round+1)
	}
	testing.SetRealm(testing.NewUserRealm(dave))
	uassert.AbortsContains(t, cur, "has not started", func() { CheckIn(cross(cur), late) })
	skipToHeight(RoundStart(round+1, window))
	checkInAs(cur, dave, late)
}

func TestCloseRoundSplitsPot(cur realm, t *testing.T) {
	id := openTable(cur, 5, 100, 1)
	fundRealm(1000)
	b1 := bookAs(cur, bob, id, 100)
	b2 := bookAs(cur, carol, id, 100)
	bookAs(cur, dave, id, 100) // dave never checks in
	round := roundOf(t, b1)
	skipToHeight(RoundStart(round, 1))
	checkInAs(cur, bob, b1)
	checkInAs(cur, carol, b2)
	skipToDeadline(round, 1)
	before := balanceOf(bob)
	CloseRound(cross(cur), id, round)
	// Pot 100 split two ways: 50 each, plus the 100 deposit back.
	if got := balanceOf(bob) - before; got != 150 {
		t.Fatalf("bob payout = %d, want 150", got)
	}
	if got := EscrowBalance(id, round); got != 0 {
		t.Fatalf("escrow after close = %d, want 0", got)
	}
	uassert.AbortsContains(t, cur, "round already closed", func() { CloseRound(cross(cur), id, round) })
}

func TestCloseRoundNoShowsGoToHost(cur realm, t *testing.T) {
	id := openTable(cur, 5, 100, 1)
	fundRealm(1000)
	b := bookAs(cur, bob, id, 100)
	round := roundOf(t, b)
	skipToDeadline(round, 1)
	before := balanceOf(alice)
	CloseRound(cross(cur), id, round)
	if got := balanceOf(alice) - before; got != 100 {
		t.Fatalf("host payout = %d, want 100", got)
	}
}

func TestCloseRoundEarlyFails(cur realm, t *testing.T) {
	id := openTable(cur, 2, 100, 100000)
	fundRealm(1000)
	b := bookAs(cur, bob, id, 100)
	uassert.AbortsContains(t, cur, "round is still open", func() { CloseRound(cross(cur), id, roundOf(t, b)) })
}

func TestFreeTable(cur realm, t *testing.T) {
	id := openTable(cur, 2, 0, 1)
	b := bookAs(cur, bob, id, 0)
	round := roundOf(t, b)
	skipToDeadline(round, 1)
	CloseRound(cross(cur), id, round)
	if bk, _ := GetBooking(b); !bk.Settled {
		t.Fatalf("free booking should settle")
	}
}

func TestEscrowAccounting(cur realm, t *testing.T) {
	id := openTable(cur, 3, 100, 10)
	fundRealm(1000)
	b1 := bookAs(cur, bob, id, 100)
	bookAs(cur, carol, id, 100)
	round := roundOf(t, b1)
	if got := EscrowBalance(id, round); got != 200 {
		t.Fatalf("escrow = %d, want 200", got)
	}
	skipToHeight(RoundStart(round, 10))
	checkInAs(cur, bob, b1)
	skipToDeadline(round, 10)
	beforeBob := balanceOf(bob)
	beforeCarol := balanceOf(carol)
	CloseRound(cross(cur), id, round)
	if got := EscrowBalance(id, round); got != 0 {
		t.Fatalf("escrow after close = %d, want 0", got)
	}
	if got := balanceOf(bob) - beforeBob; got != 200 {
		t.Fatalf("bob payout = %d, want 200 (deposit plus the forfeited seat)", got)
	}
	if got := balanceOf(carol) - beforeCarol; got != 0 {
		t.Fatalf("carol payout = %d, want 0", got)
	}
}

func TestCloseTableRefundsUpcoming(cur realm, t *testing.T) {
	id := openTable(cur, 3, 100, 10)
	fundRealm(1000)
	b := bookAs(cur, bob, id, 100)
	round := roundOf(t, b)
	before := balanceOf(bob)
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseTable(cross(cur), id)
	if got := EscrowBalance(id, round); got != 0 {
		t.Fatalf("escrow after close table = %d, want 0", got)
	}
	if got := balanceOf(bob) - before; got != 100 {
		t.Fatalf("refund = %d, want 100", got)
	}
	if bk, _ := GetBooking(b); !bk.Settled {
		t.Fatalf("refunded booking should be settled")
	}
	if !Cancelled(id, round) {
		t.Fatalf("round should be marked cancelled")
	}
	uassert.AbortsContains(t, cur, "table is closed", func() { Book(cross(cur), id, CurrentRound(mustTable(id).Window)+1) })
	skipToDeadline(round, 10)
	uassert.AbortsContains(t, cur, "cancelled", func() { CloseRound(cross(cur), id, round) })
}

func TestCloseTableKeepsRunningRound(cur realm, t *testing.T) {
	id := openTable(cur, 3, 100, 10)
	fundRealm(1000)
	b := bookAs(cur, bob, id, 100)
	round := roundOf(t, b)
	skipToHeight(RoundStart(round, 10))
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseTable(cross(cur), id)
	if bk, _ := GetBooking(b); bk.Settled {
		t.Fatalf("a booking in the running round must keep its commitment")
	}
	if got := EscrowBalance(id, round); got != 100 {
		t.Fatalf("running round escrow = %d, want 100", got)
	}
	checkInAs(cur, bob, b)
}

func TestCloseTableGuards(cur realm, t *testing.T) {
	id := openTable(cur, 2, 100, 100)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsContains(t, cur, "only the host", func() { CloseTable(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseTable(cross(cur), id)
	uassert.AbortsContains(t, cur, "already closed", func() { CloseTable(cross(cur), id) })
	uassert.PanicsContains(t, cur, "no such table", func() { mustTable(99) })
}

func TestTwoRoundsOpenAtOnce(cur realm, t *testing.T) {
	id := openTable(cur, 3, 100, 10)
	fundRealm(1000)
	b1 := bookAs(cur, bob, id, 100)
	r1 := roundOf(t, b1)
	skipToHeight(RoundStart(r1, 10))
	checkInAs(cur, bob, b1)
	b2 := bookAs(cur, bob, id, 100)
	r2 := roundOf(t, b2)
	if r2 != r1+1 {
		t.Fatalf("rounds = %d, %d; want consecutive", r1, r2)
	}
	skipToDeadline(r1, 10)
	CloseRound(cross(cur), id, r1)
	if bk, _ := GetBooking(b2); bk.Settled || bk.Checked {
		t.Fatalf("settling round %d changed booking in round %d", r1, r2)
	}
	if got := EscrowBalance(id, r2); got != 100 {
		t.Fatalf("round %d escrow = %d, want 100", r2, got)
	}
}

func TestPadKeepsNumericOrder(cur realm, t *testing.T) {
	for _, pair := range [][2]int64{{9, 10}, {999999999, 1000000000}, {0, 1}} {
		if !(pad(pair[0]) < pad(pair[1])) {
			t.Fatalf("pad(%d) >= pad(%d): %q >= %q", pair[0], pair[1], pad(pair[0]), pad(pair[1]))
		}
	}
	if len(pad(1000000000)) != keyWidth {
		t.Fatalf("pad width = %d, want %d", len(pad(1000000000)), keyWidth)
	}
	if got := roundKey(7, 1000000000); got != pad(7)+"/"+pad(1000000000) {
		t.Fatalf("roundKey = %q", got)
	}
}

func TestRender(cur realm, t *testing.T) {
	const window = int64(100000)
	id := openTable(cur, 2, 1500000, window)
	fundRealm(2000000)
	b := bookAs(cur, bob, id, 1500000)
	round := roundOf(t, b)

	home := Render("")
	if !contains(home, "Stool") || !contains(home, "Back room") || !contains(home, "OpenTable") {
		t.Fatalf("home render missing table or open form:\n%s", home)
	}
	if !contains(home, "Closed tables") {
		t.Fatalf("home render missing the closed-table archive:\n%s", home)
	}

	tbl := Render("t/1")
	if !contains(tbl, "Escrow address") || !contains(tbl, "Close the table") || !contains(tbl, "1 of 2 stools free") {
		t.Fatalf("table render missing escrow or controls:\n%s", tbl)
	}
	pay := Render("book/1")
	if !contains(tbl, ":book/1") || contains(tbl, "exec=\"Book\"") || !contains(pay, "-send \"1500000ugnot\"") || !contains(pay, "-gas-fee ${GAS_FEE:-1000000ugnot}") || !contains(pay, "-gas-wanted ${GAS_WANTED:-300000000}") {
		t.Fatalf("table render missing a payable booking command or link:\n%s", tbl)
	}
	if !contains(pay, "-args 1 -args "+strconv.FormatInt(round, 10)) || contains(pay, "-password-stdin") {
		t.Fatalf("booking command is not raw interactive gnokey syntax:\n%s", pay)
	}

	clockPath := "clock/1/" + strconv.FormatInt(round, 10)
	if !contains(Render(clockPath), "Check-in opens in ") {
		t.Fatalf("wrong clock before check-in: %s", Render(clockPath))
	}

	// Before the round starts the receipt explains when check-in opens.
	receipt := Render("b/1")
	if !contains(receipt, "Guest") || !contains(receipt, "Check-in opens at block") {
		t.Fatalf("pre-round receipt = \n%s", receipt)
	}
	if contains(receipt, "exec=\"CheckIn\"") {
		t.Fatalf("pre-round receipt must not offer a check-in that would abort:\n%s", receipt)
	}

	// At the round start the check-in form appears.
	skipToHeight(RoundStart(round, window))
	if got := Render(clockPath); got != "Check-in closes in 100000 blocks" {
		t.Fatalf("clock at first block: %s", got)
	}
	if !contains(Render("b/1"), "exec=\"CheckIn\"") {
		t.Fatalf("open receipt missing check-in form")
	}
	if !contains(Render("round/1/"+strconv.FormatInt(round, 10)), "Escrow balance") {
		t.Fatalf("round render missing balance")
	}
	skipToDeadline(round, window)
	if !contains(Render(clockPath), "Check-in closed at block ") {
		t.Fatalf("clock at deadline: %s", Render(clockPath))
	}
	if receipt := Render("b/1"); !contains(receipt, "Settle this round") || contains(receipt, "exec=\"CheckIn\"") {
		t.Fatalf("ended receipt should guide guests to settlement: %s", receipt)
	}
	if !contains(Render("t/999"), "404") {
		t.Fatalf("unknown table should 404")
	}
	if !contains(Render("b/999"), "404") {
		t.Fatalf("unknown booking should 404")
	}
}

func TestRenderSettlementKeepsGuests(cur realm, t *testing.T) {
	id := openTable(cur, 2, 100, 1)
	fundRealm(1000)
	b1 := bookAs(cur, bob, id, 100)
	bookAs(cur, carol, id, 100)
	round := roundOf(t, b1)
	skipToHeight(RoundStart(round, 1))
	checkInAs(cur, bob, b1)
	skipToDeadline(round, 1)
	CloseRound(cross(cur), id, round)

	page := Render("round/1/" + strconv.FormatInt(round, 10))
	// shortAddr: g1us84…jlj for bob, g1w4ek…dwpn for carol.
	if !contains(page, "g1us84") || !contains(page, "g1w4ek") {
		t.Fatalf("settled round hid the guests:\n%s", page)
	}
	if !contains(page, "won") || !contains(page, "forfeited") {
		t.Fatalf("settled round hid the outcome:\n%s", page)
	}
	// bob's receipt names the guest and the payout.
	if !contains(Render("b/1"), "g1us84") || !contains(Render("b/1"), "won") {
		t.Fatalf("settled receipt hid guest or payout:\n%s", Render("b/1"))
	}
	// Closing the table archives it on the home page.
	testing.SetRealm(testing.NewUserRealm(alice))
	CloseTable(cross(cur), id)
	home := Render("")
	if !contains(home, "Closed tables") || !contains(home, "Back room") {
		t.Fatalf("closed table missing from the archive:\n%s", home)
	}
}

func TestRenderFullTableAndFreePot(cur realm, t *testing.T) {
	id := openTable(cur, 1, 0, 1)
	fundRealm(1000)
	b := bookAs(cur, bob, id, 0)
	round := roundOf(t, b)
	page := Render("t/1")
	if !contains(page, "This sitting is full") || contains(page, ":book/1") {
		t.Fatalf("full table did not explain availability:\n%s", page)
	}
	if got := Render("book/1"); !contains(got, "full") {
		t.Fatalf("full booking page = %s", got)
	}
	skipToDeadline(round, 1)
	CloseRound(cross(cur), id, round)
	page = Render("round/1/" + strconv.FormatInt(round, 10))
	if contains(page, "Forfeited pot") || contains(page, "Host payout") || contains(page, "Deposit |") {
		t.Fatalf("free table showed zero pot or deposit rows:\n%s", page)
	}
	if !contains(Render("b/1"), "forfeited") {
		t.Fatalf("free no-show lost its status")
	}
}

func TestHostLimitAndBoardRange(cur realm, t *testing.T) {
	id := openTable(cur, 2, 0, 10)
	for i := 1; i < 8; i++ {
		OpenTable(cross(cur), "Old table", 1, 0, 10)
	}
	uassert.AbortsContains(t, cur, "at most 8", func() { OpenTable(cross(cur), "Ninth", 1, 0, 10) })
	CloseTable(cross(cur), id)
	for i := 0; i < maxListed; i++ {
		id = OpenTable(cross(cur), "Recent table", 1, 0, 10)
		CloseTable(cross(cur), id)
	}
	page := Render("")
	if !contains(page, "Recent table") {
		t.Fatalf("board did not list recent tables")
	}
	// The closed archive has its own 50-row window.
	for i := 0; i < maxListed+5; i++ {
		id = OpenTable(cross(cur), "Gap table", 1, 0, 10)
		CloseTable(cross(cur), id)
	}
	id = OpenTable(cross(cur), "Open across gap", 2, 0, 10)
	page = Render("")
	if !contains(page, "Open across gap") {
		t.Fatalf("board hid an open table behind newer closed ids:\n%s", page)
	}
	if !contains(Render("t/1"), "Back room") {
		t.Fatalf("older table lost its direct link")
	}
}


func TestBookRejectsStaleRound(cur realm, t *testing.T) {
	const window = int64(10)
	id := openTable(cur, 2, 100, window)
	fundRealm(1000)
	round := CurrentRound(window) + 1
	skipToHeight(RoundStart(round, window))
	testing.SetRealm(testing.NewUserRealm(bob))
	testing.SetOriginSend(chain.NewCoins(chain.NewCoin("ugnot", 100)))
	uassert.AbortsContains(t, cur, "stale booking round", func() { Book(cross(cur), id, round) })
	if BookingCount() != 0 || EscrowBalance(id, round) != 0 {
		t.Fatal("stale booking changed state")
	}
	if got := Render("book/1"); !contains(got, "round "+strconv.FormatInt(CurrentRound(window)+1, 10)) || !contains(got, "-args 1 -args "+strconv.FormatInt(CurrentRound(window)+1, 10)) {
		t.Fatalf("booking page did not pin current round: %s", got)
	}
}

func TestUnsettledRoundSurvivesArchiveCap(cur realm, t *testing.T) {
	const window = int64(1)
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	id := openTable(cur, 2, 100, window)
	fundRealm(1000)
	first := bookAs(cur, bob, id, 100)
	firstRound := roundOf(t, first)
	skipToDeadline(firstRound, window)
	// Keep creating and settling new rounds, leaving firstRound unresolved.
	for i := 0; i < 15; i++ {
		fundRealm(1000)
		skipToHeight(RoundStart(CurrentRound(window), window))
		b := bookAs(cur, carol, id, 100)
		r := roundOf(t, b)
		skipToDeadline(r, window)
		CloseRound(cross(cur), id, r)
	}
	if got := UnsettledRounds(id); len(got) != 1 || got[0] != firstRound {
		t.Fatalf("unsettled index = %v, want [%d]", got, firstRound)
	}
	page := Render("t/1")
	if !contains(page, "Round "+strconv.FormatInt(firstRound, 10)+" (ready to settle)") {
		t.Fatalf("old unresolved round vanished from table: %s", page)
	}
	if !contains(Render("status/"+strconv.Itoa(first)), "no-show, awaiting settlement") {
		t.Fatal("direct receipt lookup lost no-show status")
	}
}

func TestBoardIndexesVisitOnlyMatchingRows(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	for i := 0; i < maxListed+5; i++ {
		id := OpenTable(cross(cur), "Opposite", 1, 0, 10)
		CloseTable(cross(cur), id)
	}
	id := OpenTable(cross(cur), "Visible open", 2, 0, 10)
	visits := 0
	openTbls.ReverseIterate("", "", func(string, any) bool { visits++; return false })
	page := Render("")
	if !contains(page, "Visible open") || !openTbls.Has(pad(int64(id))) || visits != 1 {
		t.Fatalf("open index was not bounded: visits=%d page=%s", visits, page)
	}
}
