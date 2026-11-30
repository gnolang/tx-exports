// Package seatdoor reads the authoritative workshop ledger at the door. It
// keeps no copy of the roster and needs no administrator or synchronization.
package seatdoor

import (
	"strconv"
	"strings"

	"gno.land/r/g1v8fvz5nxrej2mdrxqleaw0dcrm5sl2qje8ns79/thirdseat"
)

// Admission reports the credential state. A holder-signed Redeem call in
// thirdseat proves wallet control and consumes the ticket.
func Admission(board uint64, seat int, attendee address) string {
	if board < 1 || board > thirdseat.BoardCount() || seat < 1 || seat > thirdseat.SeatCount(board) {
		return "UNKNOWN SEAT"
	}
	if thirdseat.Owner(board, seat) != attendee { return "WRONG HOLDER" }
	if thirdseat.Status(board) == "draft" { return "DRAFT" }
	if thirdseat.IsRedeemed(board, seat) { return "CHECKED IN" }
	return "READY"
}

// VerifyCheckIn lets a station check its own fresh challenge. An earlier
// redemption, a legacy check-in and a different station return false.
func VerifyCheckIn(board uint64, seat int, reference string) bool {
	if len(reference) != 32 || board < 1 || board > thirdseat.BoardCount() ||
		seat < 1 || seat > thirdseat.SeatCount(board) {
		return false
	}
	return thirdseat.IsRedeemed(board, seat) && thirdseat.DoorReference(board, seat) == reference
}

func Render(path string) string {
	intro := "# Third Seat · Door register\n\n"
	path = strings.Trim(path, "/")
	if path == "" { return intro + "Open a board number after the colon to see its current workshop holders. For one credential, open `board/seat/address`." }
	parts := strings.Split(path, "/")
	board, err := strconv.ParseUint(parts[0], 10, 64)
	if err != nil || board < 1 || board > thirdseat.BoardCount() { return intro + "Unknown board." }
	if len(parts) == 3 {
		seat, err := strconv.Atoi(parts[1])
		if err != nil { return intro + "Unknown seat." }
		return intro + "**" + Admission(board, seat, address(parts[2])) + "**"
	}
	if len(parts) != 1 { return intro + "Expected a board number or `board/seat/address`." }
	out := intro + "Board " + strconv.FormatUint(board, 10) + " · " + thirdseat.Status(board) + "\n\n"
	for seat := 1; seat <= thirdseat.SeatCount(board); seat++ {
		holder := thirdseat.Owner(board, seat)
		out += "- Seat " + strconv.Itoa(seat) + " · " + thirdseat.Label(board, seat) + " · `" + string(holder) + "` · " + Admission(board, seat, holder) + "\n"
	}
	return out
}
