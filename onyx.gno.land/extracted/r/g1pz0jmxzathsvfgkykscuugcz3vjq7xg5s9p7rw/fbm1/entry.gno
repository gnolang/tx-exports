package fbm1

import (
	"strconv"
	"strings"
)

// Measurement realm for Foul Brew M1: verifies one ticket or move proof per call.
var count int
var last string

func list10(csv string) [][]byte {
	var out [][]byte
	for _, s := range strings.Split(csv, ",") {
		if s == "" {
			out = append(out, nil)
		} else {
			out = append(out, decodeHex(s, 10, "commitment"))
		}
	}
	return out
}

func Ticket(cur realm, tableID int, seats, nullifier, commit, proof string) string {
	checkTicket(uint64(tableID), list10(seats), decodeHex(nullifier, 32, "nullifier"), commit, proof)
	count++
	last = "ticket " + commit
	return last
}

func Move(cur realm, tableID, round, mode int, roles, seats, tickets, nullifier string, action int, proof string) string {
	var rs []uint8
	for _, r := range strings.Split(roles, ",") {
		v, _ := strconv.Atoi(r)
		rs = append(rs, uint8(v))
	}
	checkMove(uint64(tableID), uint16(round), uint8(mode), rs, list10(seats), list10(tickets), decodeHex(nullifier, 32, "nullifier"), uint64(action), proof)
	count++
	last = "move action " + strconv.Itoa(action)
	return last
}

func Render(_ string) string {
	return "# Foul Brew M1 measurement\n\nProofs verified: " + strconv.Itoa(count) + "\n\nLast: " + last
}
