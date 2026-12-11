package grantrooms

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// A deliberately bounded atomic batch. A failed entry rolls back every room,
// event, index and attached coin transfer in the transaction.
const MaxBatchRooms = 3

// AddRoomsBatch accepts newline-separated rows of name|team|manager|allocation.
// Labels containing delimiters are rejected by the client. Every row is
// validated by AddRoom, and the request key is unique per signer.
func AddRoomsBatch(cur realm, programID int64, entries string, key string) int64 {
	signer := directSetupCaller(cur)
	assertNewRequest(signer, key)
	if len(entries) > 1024 {
		panic("batch payload too large")
	}
	rows := strings.Split(entries, "\n")
	if len(rows) < 1 || len(rows) > MaxBatchRooms {
		panic("batch must contain 1 to 3 rooms")
	}
	firstID := nextID(lastRoomID)
	for _, row := range rows {
		parts := strings.Split(row, "|")
		if len(parts) != 4 {
			panic("invalid batch room entry")
		}
		amount, err := strconv.ParseInt(parts[3], 10, 64)
		if err != nil {
			panic("invalid batch allocation")
		}
		AddRoom(cur, programID, parts[0], parts[1], address(parts[2]), amount)
	}
	rememberRequest(signer, key, Operation{Kind: "AddRoomsBatch", ResultID: firstID, Amount: int64(len(rows)), Payload: strconv.FormatInt(programID, 10) + ":" + entries})
	return firstID
}

// FundRoomsBatch accepts roomID:amount pairs separated by commas. All rooms
// must belong to the signer, be active, and have sufficient unfilled budgets.
// Attached ugnot must equal the sum exactly. No partial deposits are possible.
func FundRoomsBatch(cur realm, entries string, key string) int64 {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("direct user call required")
	}
	signer := caller.Address()
	assertNewRequest(signer, key)
	if len(entries) > 160 {
		panic("batch payload too large")
	}
	rows := strings.Split(entries, ",")
	if len(rows) < 1 || len(rows) > MaxBatchRooms {
		panic("batch must contain 1 to 3 rooms")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != grantDenom || coins[0].Amount <= 0 {
		panic("attach a positive ugnot amount only")
	}
	var ids []int64
	var amounts []int64
	var total int64
	seen := make(map[int64]bool)
	for _, row := range rows {
		pair := strings.Split(row, ":")
		if len(pair) != 2 {
			panic("invalid batch funding entry")
		}
		id, e1 := strconv.ParseInt(pair[0], 10, 64)
		amount, e2 := strconv.ParseInt(pair[1], 10, 64)
		if e1 != nil || e2 != nil || id <= 0 || amount <= 0 {
			panic("invalid batch funding amount")
		}
		if seen[id] {
			panic("duplicate room in batch")
		}
		seen[id] = true
		room := ReadRoom(id)
		if ReadProgram(room.ProgramID).Owner != signer {
			panic("program owner required")
		}
		assertRoomActive(id)
		if amount > room.Allocated-room.Funded {
			panic("funding exceeds room allocation")
		}
		if amount > maxID-total {
			panic("batch total overflow")
		}
		total += amount
		ids = append(ids, id)
		amounts = append(amounts, amount)
	}
	if total != coins[0].Amount {
		panic("attached funds must match batch total")
	}
	bank := banker.NewBanker(banker.BankerTypeOriginSend, cur)
	for i, id := range ids {
		room := ReadRoom(id)
		amount := amounts[i]
		bank.SendCoins(cur.Address(), room.Treasury, chain.NewCoins(chain.NewCoin(grantDenom, amount)))
		room.Funded += amount
		rooms[id] = room
		chain.Emit("RoomFunded", "room_id", strconv.FormatInt(id, 10), "amount", strconv.FormatInt(amount, 10), "owner", string(signer))
	}
	rememberRequest(signer, key, Operation{Kind: "FundRoomsBatch", ResultID: ids[0], Amount: total, Payload: entries})
	return total
}
