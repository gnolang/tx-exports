package source

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const owner address = "g1sq5ms7axt3ew60sphtr02n8tdg58hltrumz478"
const moveAction = "/r/g1sq5ms7axt3ew60sphtr02n8tdg58hltrumz478/seatferry/source$help&func=Move"

type seatRecord struct {
	id    int
	moved bool
}

var seats = map[address]seatRecord{}
var issued = map[int]bool{}
var nominated string
var readSuccessor func(address) int
var receiveSeat func(realm, address, int)

func requireOwner(cur realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() || caller.Address() != owner {
		panic("source owner only")
	}
	_, _, _, session := runtime.GetSessionInfo()
	if session {
		panic("source owner master key required")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach coins")
	}
}

func validMember(member address) bool {
	text := member.String()
	return strings.HasPrefix(text, "g1") && text == strings.ToLower(text) && member.IsValid()
}

func validSuccessorPath(path string) bool {
	parts := strings.Split(path, "/")
	if len(parts) != 5 || parts[0] != "gno.land" || parts[1] != "r" || parts[4] != "successor" {
		return false
	}
	account := address(parts[2])
	if account == owner || !validMember(account) {
		return false
	}
	cohort := parts[3]
	if len(cohort) == 0 || len(cohort) > 20 || cohort[0] < 'a' || cohort[0] > 'z' {
		return false
	}
	separator := false
	for index := 1; index < len(cohort); index++ {
		char := cohort[index]
		switch {
		case char >= 'a' && char <= 'z', char >= '0' && char <= '9':
			separator = false
		case (char == '_' || char == '-') && !separator:
			separator = true
		default:
			return false
		}
	}
	return !separator
}

func Issue(cur realm, member address, seatID int) {
	requireOwner(cur)
	if readSuccessor != nil {
		panic("issuance is closed after binding")
	}
	if !validMember(member) {
		panic("invalid member address")
	}
	if seatID <= 0 {
		panic("seat ID must be positive")
	}
	if seats[member].id != 0 {
		panic("member already has a seat")
	}
	if issued[seatID] {
		panic("seat ID already issued")
	}
	issued[seatID] = true
	seats[member] = seatRecord{id: seatID}
	chain.Emit("SeatIssued", "member", member.String(), "seat", strconv.Itoa(seatID))
}

func Nominate(cur realm, path string) {
	requireOwner(cur)
	if readSuccessor != nil {
		panic("successor already bound")
	}
	if !validSuccessorPath(path) {
		panic("invalid successor path")
	}
	nominated = path
	chain.Emit("SuccessorNominated", "path", path)
}

func Bind(cur realm, reader func(address) int, receiver func(realm, address, int)) {
	if nominated == "" || cur.Previous().PkgPath() != nominated {
		panic("only the nominated successor can bind")
	}
	if readSuccessor != nil {
		panic("successor already bound")
	}
	if reader == nil || receiver == nil {
		panic("both successor callbacks are required")
	}
	readSuccessor = reader
	receiveSeat = receiver
	chain.Emit("SuccessorBound", "path", nominated)
}

func Move(cur realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("sign a direct source call")
	}
	_, _, _, session := runtime.GetSessionInfo()
	if session {
		panic("member master key required")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach coins")
	}
	member := caller.Address()
	seat := seats[member]
	if seat.id == 0 {
		panic("no seat to move")
	}
	if seat.moved {
		panic("seat already moved")
	}
	if receiveSeat == nil {
		panic("no successor bound")
	}
	seat.moved = true
	seats[member] = seat
	receiveSeat(cross(cur), member, seat.id)
	if readSuccessor(member) != seat.id {
		panic("successor did not preserve the seat ID")
	}
	chain.Emit("SeatMoved", "member", member.String(), "seat", strconv.Itoa(seat.id), "successor", nominated)
}

func LocalSeat(member address) int {
	seat := seats[member]
	if seat.moved {
		return 0
	}
	return seat.id
}

func EligibleSeat(member address) int {
	seat := seats[member]
	if !seat.moved {
		return seat.id
	}
	if readSuccessor != nil && readSuccessor(member) == seat.id {
		return seat.id
	}
	return 0
}

func Render(path string) string {
	const heading = "# Seatferry source roster\n\n"
	if path != "" && !validMember(address(path)) {
		return heading + "Enter a valid lowercase Gno address."
	}
	status := "No successor nominated."
	var destination string
	if nominated != "" {
		destination = "[" + nominated + "](" + strings.TrimPrefix(nominated, "gno.land") + ")"
		status = "Nominated successor: " + destination + ". Moves are not open until it binds."
	}
	if readSuccessor != nil {
		status = "Permanently bound to " + destination + ". Issuance is closed."
	}
	if path == "" {
		return heading + status + "\n\nAppend `:<your Gno address>` to this page URL to look up your seat."
	}
	member := address(path)
	seat := seats[member]
	if seat.id == 0 {
		return heading + "No seat on this roster.\n\n" + status
	}
	label := "Seat #" + strconv.Itoa(seat.id)
	if seat.moved {
		if EligibleSeat(member) == 0 {
			return heading + label + " moved to " + destination + " and is no longer eligible. It cannot return to this roster."
		}
		return heading + label + " is active at " + destination + ". Use the same door to check in."
	}
	view := heading + label + " is active on the source roster.\n\n" + status
	if receiveSeat == nil {
		return view
	}
	return view + "\n\nMoving is optional and irreversible. You keep your number and use the same door, but the successor can pause new moves or retire your seat after it moves. Sign with your own wallet and attach no coins. [Move my seat](" + moveAction + ")"
}
