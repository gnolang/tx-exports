package grantrooms

import (
	"chain/runtime"
	"strconv"
	"strings"
)

// Caller-supplied keys are unique per signer. The transaction either commits
// both the operation and its key, or rolls back both, including attached funds.
type Operation struct {
	Kind     string
	ResultID int64
	Amount   int64
	Treasury address
	Payload  string
}

var operations = make(map[address]map[string]Operation)

func checkRequestID(key string) {
	if len(key) < 16 || len(key) > 64 {
		panic("request key must be 16 to 64 characters")
	}
	for _, r := range key {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '-' || r == '_') {
			panic("invalid request key")
		}
	}
}
func assertNewRequest(signer address, key string) {
	checkRequestID(key)
	if _, exists := operations[signer][key]; exists {
		panic("request already committed")
	}
}
func rememberRequest(signer address, key string, operation Operation) {
	if operations[signer] == nil {
		operations[signer] = make(map[string]Operation)
	}
	operations[signer][key] = operation
}
func OperationResultID(signer address, key string) int64 {
	checkRequestID(key)
	return operations[signer][key].ResultID
}
func ReadOperation(signer address, key string) Operation {
	checkRequestID(key)
	return operations[signer][key]
}
func CreateProgramOnce(cur realm, name string, template string, key string) int64 {
	signer := directSetupCaller(cur)
	assertNewRequest(signer, key)
	id := CreateProgram(cur, name, template)
	rememberRequest(signer, key, Operation{Kind: "CreateProgram", ResultID: id, Payload: strings.Join([]string{name, template}, "\x00")})
	return id
}
func AddRoomOnce(cur realm, programID int64, name string, team string, manager address, allocated int64, key string) (int64, address) {
	signer := directSetupCaller(cur)
	assertNewRequest(signer, key)
	id, treasury := AddRoom(cur, programID, name, team, manager, allocated)
	rememberRequest(signer, key, Operation{Kind: "AddRoom", ResultID: id, Treasury: treasury, Payload: strings.Join([]string{strconv.FormatInt(programID, 10), name, team, string(manager), strconv.FormatInt(allocated, 10)}, "\x00")})
	return id, treasury
}
func FundRoomOnce(cur realm, roomID int64, key string) int64 {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("direct user call required")
	}
	signer := caller.Address()
	assertNewRequest(signer, key)
	before := ReadRoom(roomID).Funded
	funded := fundRoom(cur, roomID)
	rememberRequest(signer, key, Operation{Kind: "FundRoom", ResultID: roomID, Amount: funded - before})
	return funded
}
