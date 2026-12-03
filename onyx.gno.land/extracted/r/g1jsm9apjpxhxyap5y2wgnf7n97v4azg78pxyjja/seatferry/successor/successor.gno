package successor

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	source "gno.land/r/g1sq5ms7axt3ew60sphtr02n8tdg58hltrumz478/seatferry/source"
)

const owner address = "g1jsm9apjpxhxyap5y2wgnf7n97v4azg78pxyjja"
const sourcePath = "gno.land/r/g1sq5ms7axt3ew60sphtr02n8tdg58hltrumz478/seatferry/source"

type receipt struct {
	id      int
	expired bool
}

var seats = map[address]receipt{}
var accepting bool

func requireOwner(cur realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address() != owner {
		panic("successor owner only")
	}
	_, _, _, session := runtime.GetSessionInfo()
	if session {
		panic("successor owner master key required")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach coins")
	}
}

func Connect(cur realm) {
	requireOwner(cur)
	source.Bind(cross(cur), Seat, Receive)
}

func SetAccepting(cur realm, enabled bool) {
	requireOwner(cur)
	accepting = enabled
	chain.Emit("AcceptingChanged", "accepting", strconv.FormatBool(enabled))
}

func Receive(cur realm, member address, seatID int) {
	if cur.Previous().PkgPath() != sourcePath {
		panic("only the source roster can send a seat")
	}
	if seatID <= 0 {
		panic("seat ID must be positive")
	}
	if seats[member].id != 0 {
		panic("seat already received")
	}
	if !accepting {
		panic("new moves are paused at the successor")
	}
	seats[member] = receipt{id: seatID}
	chain.Emit("SeatReceived", "member", member.String(), "seat", strconv.Itoa(seatID))
}

func Expire(cur realm, member address) {
	requireOwner(cur)
	seat := seats[member]
	if seat.id == 0 || seat.expired {
		panic("no active successor seat")
	}
	seat.expired = true
	seats[member] = seat
	chain.Emit("SeatExpired", "member", member.String(), "seat", strconv.Itoa(seat.id))
}

func Seat(member address) int {
	seat := seats[member]
	if seat.expired {
		return 0
	}
	return seat.id
}

func Render(path string) string {
	const heading = "# Seatferry successor roster\n\n"
	status := "New moves are paused. Active moved seats can still check in."
	if accepting {
		status = "This roster is accepting moves from its source."
	}
	view := heading + status + "\n\n[View the source roster](" + strings.TrimPrefix(sourcePath, "gno.land") + "). Moves are irreversible. The successor owner can retire a moved seat."
	if path == "" {
		return view + "\n\nAppend `:<your Gno address>` to this page URL to look up your seat."
	}
	member := address(path)
	if !strings.HasPrefix(path, "g1") || path != strings.ToLower(path) || !member.IsValid() {
		return view + "\n\nEnter a valid lowercase Gno address."
	}
	seat := seats[member]
	if seat.id == 0 {
		return view + "\n\nNo seat on this roster."
	}
	label := "\n\nSeat #" + strconv.Itoa(seat.id)
	if seat.expired {
		return view + label + " has expired and cannot return to the source."
	}
	return view + label + " is active. Use the same door to check in."
}
