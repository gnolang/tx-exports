package stele

import (
	"chain/runtime"
	"chain/runtime/unsafe"
)

// Capture the deployer once at initialization. Later calls authenticate
// the immediate wallet caller, never the transaction origin alone.
var committeeAdmin = unsafe.OriginCaller()
var admissions = make(map[[32]byte]bool)

func requireAdmin(direct bool, caller address) {
	if !direct || caller != committeeAdmin {
		panic("committee administration requires the deployer wallet")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("committee administration does not accept a payment")
	}
}

// AdmitWitness authorizes one registration without reserving a seat.
func AdmitWitness(cur realm, pubkey [32]byte) {
	caller := cur.Previous()
	requireAdmin(caller.IsUserCall(), caller.Address())
	if _, exists := witnesses[pubkey]; exists {
		panic("witness key is already registered")
	}
	if _, slashed := slashedWitnesses[pubkey]; slashed {
		panic("witness key was slashed")
	}
	runtime.AssertOriginCall()
	admissions[pubkey] = true
}

// EvictWitness revokes a pending admission or starts the normal bonded exit.
func EvictWitness(cur realm, pubkey [32]byte) {
	caller := cur.Previous()
	requireAdmin(caller.IsUserCall(), caller.Address())
	if admissions[pubkey] {
		runtime.AssertOriginCall()
		delete(admissions, pubkey)
		return
	}
	witness, exists := witnesses[pubkey]
	if !exists {
		panic("unknown witness")
	}
	if witness.WithdrawAfter != 0 {
		panic("witness exit already requested")
	}
	runtime.AssertOriginCall()
	startWitnessExit(pubkey, witness)
}
