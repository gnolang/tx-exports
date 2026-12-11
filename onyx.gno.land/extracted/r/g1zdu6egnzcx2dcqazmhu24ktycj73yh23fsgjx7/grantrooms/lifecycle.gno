package grantrooms

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strconv"

	"gno.land/r/g1zdu6egnzcx2dcqazmhu24ktycj73yh23fsgjx7/grantvendor"
)

// Candidate V2 custody policy. No change to the deployed V1 package is implied.
const CloseNoticeBlocks int64 = 100

type RoomLifecycle struct {
	Frozen             bool
	Closed             bool
	PendingManager     address
	CloseHeight        int64
	CloseApproved      bool
	CloseOwnerRevision int64
	Returned           int64
	RecoveredUntracked int64
	ApprovalThreshold  int64
}
type invoiceApproval struct {
	Owner         address
	Manager       address
	RoomRevision  int64
	OwnerRevision int64
}

var (
	lifecycle          = make(map[int64]RoomLifecycle)
	ownershipProposals = make(map[int64]address)
	approvals          = make(map[int64]map[int64]invoiceApproval)
	roomRevision       = make(map[int64]int64)
	ownerRevision      = make(map[int64]int64)
	ownerPrograms      = make(map[address]map[int64]int64)
	ownerCounts        = make(map[address]int64)
	managerRooms       = make(map[address]map[int64]int64)
	managerCounts      = make(map[address]int64)
)

func indexOwner(owner address, id int64) {
	if ownerPrograms[owner] == nil {
		ownerPrograms[owner] = make(map[int64]int64)
	}
	ownerCounts[owner]++
	ownerPrograms[owner][ownerCounts[owner]] = id
}
func indexManager(manager address, id int64) {
	if managerRooms[manager] == nil {
		managerRooms[manager] = make(map[int64]int64)
	}
	managerCounts[manager]++
	managerRooms[manager][managerCounts[manager]] = id
}

// Historical membership indexes: verify current owner/manager from the record.
func OwnerProgramCount(owner address) int64 { return ownerCounts[owner] }
func OwnerProgramID(owner address, position int64) int64 {
	if position < 1 || position > ownerCounts[owner] {
		panic("owner program position out of range")
	}
	return ownerPrograms[owner][position]
}
func ManagerRoomCount(manager address) int64 { return managerCounts[manager] }
func ManagerRoomID(manager address, position int64) int64 {
	if position < 1 || position > managerCounts[manager] {
		panic("manager room position out of range")
	}
	return managerRooms[manager][position]
}
func ProgramCount() int64 { return lastProgramID }
func RoomCount() int64    { return lastRoomID }

func ReadRoomLifecycle(roomID int64) RoomLifecycle {
	ReadRoom(roomID)
	return lifecycle[roomID]
}
func ReadPendingProgramOwner(programID int64) address {
	ReadProgram(programID)
	return ownershipProposals[programID]
}
func ownerRoom(cur realm, roomID int64) (Room, address) {
	owner := directSetupCaller(cur)
	room := ReadRoom(roomID)
	if ReadProgram(room.ProgramID).Owner != owner {
		panic("program owner required")
	}
	return room, owner
}
func assertRoomActive(roomID int64) {
	state := lifecycle[roomID]
	if state.Closed {
		panic("room is closed")
	}
	if state.Frozen {
		panic("room is frozen")
	}
}
func FreezeRoom(cur realm, roomID int64) {
	ownerRoom(cur, roomID)
	state := lifecycle[roomID]
	if state.Closed {
		panic("room is closed")
	}
	state.Frozen = true
	lifecycle[roomID] = state
	chain.Emit("RoomFrozen", "room_id", strconv.FormatInt(roomID, 10))
}
func UnfreezeRoom(cur realm, roomID int64) {
	ownerRoom(cur, roomID)
	state := lifecycle[roomID]
	if state.Closed || state.CloseHeight != 0 || state.PendingManager != "" {
		panic("resolve room lifecycle request first")
	}
	state.Frozen = false
	lifecycle[roomID] = state
	chain.Emit("RoomUnfrozen", "room_id", strconv.FormatInt(roomID, 10))
}

// Owner can revoke spending immediately, but the successor must accept.
func ProposeManager(cur realm, roomID int64, manager address) {
	room, _ := ownerRoom(cur, roomID)
	checkManager(manager)
	state := lifecycle[roomID]
	if state.Closed || state.CloseHeight != 0 {
		panic("room closing or closed")
	}
	if manager == room.Manager {
		panic("manager unchanged")
	}
	state.Frozen = true
	state.PendingManager = manager
	roomRevision[roomID] = nextID(roomRevision[roomID])
	lifecycle[roomID] = state
	chain.Emit("ManagerProposed", "room_id", strconv.FormatInt(roomID, 10), "manager", string(manager))
}
func CancelManagerProposal(cur realm, roomID int64) {
	ownerRoom(cur, roomID)
	state := lifecycle[roomID]
	state.PendingManager = ""
	lifecycle[roomID] = state
}
func AcceptManager(cur realm, roomID int64) {
	signer := directSetupCaller(cur)
	room := ReadRoom(roomID)
	state := lifecycle[roomID]
	if state.Closed || state.CloseHeight != 0 || state.PendingManager == "" || state.PendingManager != signer {
		panic("proposed manager required")
	}
	room.Manager = signer
	rooms[roomID] = room
	state.PendingManager = ""
	lifecycle[roomID] = state
	indexManager(signer, roomID)
	chain.Emit("ManagerChanged", "room_id", strconv.FormatInt(roomID, 10), "manager", string(signer))
}
func ProposeProgramOwner(cur realm, programID int64, next address) {
	signer := directSetupCaller(cur)
	program := ReadProgram(programID)
	if signer != program.Owner {
		panic("program owner required")
	}
	checkManager(next)
	if next == signer {
		panic("owner unchanged")
	}
	ownershipProposals[programID] = next
}
func CancelProgramOwnerProposal(cur realm, programID int64) {
	signer := directSetupCaller(cur)
	if signer != ReadProgram(programID).Owner {
		panic("program owner required")
	}
	delete(ownershipProposals, programID)
}
func AcceptProgramOwner(cur realm, programID int64) {
	signer := directSetupCaller(cur)
	program := ReadProgram(programID)
	if ownershipProposals[programID] != signer {
		panic("proposed program owner required")
	}
	program.Owner = signer
	ownerRevision[programID] = nextID(ownerRevision[programID])
	programs[programID] = program
	delete(ownershipProposals, programID)
	indexOwner(signer, programID)
	chain.Emit("ProgramOwnerChanged", "program_id", strconv.FormatInt(programID, 10), "owner", string(signer))
}
func SetApprovalThreshold(cur realm, roomID int64, threshold int64) {
	ownerRoom(cur, roomID)
	if threshold < 0 {
		panic("threshold must be nonnegative")
	}
	state := lifecycle[roomID]
	if state.Closed {
		panic("room is closed")
	}
	state.ApprovalThreshold = threshold
	roomRevision[roomID] = nextID(roomRevision[roomID])
	lifecycle[roomID] = state
}
func ApproveInvoice(cur realm, roomID int64, invoiceID int64) {
	room, owner := ownerRoom(cur, roomID)
	assertRoomActive(roomID)
	invoice := grantvendor.ReadPayableInvoice(invoiceID)
	if invoice.Room != room.Treasury {
		panic("invoice belongs to a different room")
	}
	if approvals[roomID] == nil {
		approvals[roomID] = make(map[int64]invoiceApproval)
	}
	approvals[roomID][invoiceID] = invoiceApproval{Owner: owner, Manager: room.Manager, RoomRevision: roomRevision[roomID], OwnerRevision: ownerRevision[room.ProgramID]}
}
func RevokeInvoiceApproval(cur realm, roomID int64, invoiceID int64) {
	ownerRoom(cur, roomID)
	delete(approvals[roomID], invoiceID)
}
func checkInvoiceApproval(room Room, invoiceID int64, amount int64) {
	threshold := lifecycle[room.ID].ApprovalThreshold
	if threshold == 0 || amount < threshold {
		return
	}
	approval := approvals[room.ID][invoiceID]
	if approval.Owner != ReadProgram(room.ProgramID).Owner || approval.Manager != room.Manager || approval.RoomRevision != roomRevision[room.ID] || approval.OwnerRevision != ownerRevision[room.ProgramID] {
		panic("funder invoice approval required")
	}
}

// Closing freezes the room. Manager may consent; otherwise the funder must
// wait the notice period. The destination is always the current program owner.
func RequestRoomClose(cur realm, roomID int64) {
	ownerRoom(cur, roomID)
	state := lifecycle[roomID]
	if state.Closed || state.CloseHeight != 0 {
		panic("room already closing or closed")
	}
	if state.PendingManager != "" {
		panic("resolve manager proposal first")
	}
	state.Frozen = true
	state.CloseHeight = runtime.ChainHeight()
	state.CloseApproved = false
	lifecycle[roomID] = state
	chain.Emit("RoomCloseRequested", "room_id", strconv.FormatInt(roomID, 10))
}
func ApproveRoomClose(cur realm, roomID int64) {
	signer := directSetupCaller(cur)
	room := ReadRoom(roomID)
	state := lifecycle[roomID]
	if signer != room.Manager {
		panic("assigned room manager required")
	}
	if state.Closed || state.CloseHeight == 0 {
		panic("no pending closure")
	}
	state.CloseApproved = true
	state.CloseOwnerRevision = ownerRevision[room.ProgramID]
	lifecycle[roomID] = state
}
func CancelRoomClose(cur realm, roomID int64) {
	ownerRoom(cur, roomID)
	state := lifecycle[roomID]
	if state.Closed || state.CloseHeight == 0 {
		panic("no pending closure")
	}
	state.CloseHeight = 0
	state.CloseApproved = false
	lifecycle[roomID] = state
}
func CloseRoom(cur realm, roomID int64) {
	room, owner := ownerRoom(cur, roomID)
	state := lifecycle[roomID]
	if state.Closed || state.CloseHeight == 0 {
		panic("no pending closure")
	}
	if (!state.CloseApproved || state.CloseOwnerRevision != ownerRevision[room.ProgramID]) && runtime.ChainHeight()-state.CloseHeight < CloseNoticeBlocks {
		panic("closure notice period has not elapsed")
	}
	state.Closed = true
	state.Frozen = true
	lifecycle[roomID] = state
	returnClosedFunds(cur, room, owner)
	chain.Emit("RoomClosed", "room_id", strconv.FormatInt(roomID, 10))
}
func SweepClosedRoom(cur realm, roomID int64) {
	room, owner := ownerRoom(cur, roomID)
	if !lifecycle[roomID].Closed {
		panic("room must be closed")
	}
	returnClosedFunds(cur, room, owner)
}
func returnClosedFunds(cur realm, room Room, owner address) {
	state := lifecycle[room.ID]
	payer := cur.Sub(roomSubpath(room.ID))
	if payer.Address() != room.Treasury || owner == room.Treasury {
		panic("invalid recovery destination")
	}
	native := banker.NewReadonlyBanker().GetCoin(room.Treasury, grantDenom)
	if native <= 0 {
		return
	}
	tracked := room.Funded - room.Spent - state.Returned
	returned := native
	if tracked < returned {
		returned = tracked
	}
	untracked := native - returned
	if untracked > maxID-state.RecoveredUntracked {
		panic("recovery amount overflow")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, payer).SendCoins(room.Treasury, owner, chain.NewCoins(chain.NewCoin(grantDenom, native)))
	state.Returned += returned
	state.RecoveredUntracked += untracked
	lifecycle[room.ID] = state
	chain.Emit("RoomFundsReturned", "room_id", strconv.FormatInt(room.ID, 10), "recipient", string(owner), "tracked", strconv.FormatInt(returned, 10), "untracked", strconv.FormatInt(untracked, 10))
}
