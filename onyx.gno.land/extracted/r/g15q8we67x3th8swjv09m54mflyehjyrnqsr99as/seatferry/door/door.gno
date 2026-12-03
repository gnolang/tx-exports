package door

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	source "gno.land/r/g1sq5ms7axt3ew60sphtr02n8tdg58hltrumz478/seatferry/source"
)

const owner address = "g15q8we67x3th8swjv09m54mflyehjyrnqsr99as"
const action = "/r/g15q8we67x3th8swjv09m54mflyehjyrnqsr99as/seatferry/door$help&func=CheckIn"

var round int
var lastRound = map[address]int{}

func directMember(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("sign a direct door call")
	}
	_, _, _, session := runtime.GetSessionInfo()
	if session {
		panic("door requires a master key")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach coins")
	}
	return caller.Address()
}

func OpenRound(cur realm) {
	if directMember(cur) != owner {
		panic("door owner only")
	}
	if round == int(^uint(0)>>1) {
		panic("no more rounds available")
	}
	round++
	chain.Emit("RoundOpened", "round", strconv.Itoa(round))
}

func CheckIn(cur realm) {
	member := directMember(cur)
	if round == 0 {
		panic("no active round")
	}
	seatID := source.EligibleSeat(member)
	if seatID == 0 {
		panic("not eligible for check-in")
	}
	if lastRound[member] == round {
		panic("already checked in this round")
	}
	lastRound[member] = round
	chain.Emit("CheckedIn", "round", strconv.Itoa(round), "member", member.String(), "seat", strconv.Itoa(seatID))
}

func Render(path string) string {
	const heading = "# Seatferry check-in\n\n"
	if round == 0 {
		return heading + "No active round. Ask the door operator to open one."
	}
	view := heading + "Round " + strconv.Itoa(round) + " is open.\n\n"
	if path == "" {
		return view + "Append `:<your Gno address>` to this page URL to check your status. [Check in](" + action + ")"
	}
	member := address(path)
	if !strings.HasPrefix(path, "g1") || path != strings.ToLower(path) || !member.IsValid() {
		return view + "Enter a valid lowercase Gno address."
	}
	if lastRound[member] != 0 {
		view += "Last check-in: round " + strconv.Itoa(lastRound[member]) + ". This is an attendance record, not proof of current eligibility.\n\n"
	}
	seatID := source.EligibleSeat(member)
	if seatID == 0 {
		return view + "Not eligible for check-in."
	}
	if lastRound[member] == round {
		return view + "Seat #" + strconv.Itoa(seatID) + " is checked in for this round."
	}
	return view + "Seat #" + strconv.Itoa(seatID) + " is eligible. [Check in](" + action + ")"
}
