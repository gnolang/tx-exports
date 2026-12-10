package stele

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"time"
	"unicode/utf8"
)

const (
	witnessBondDenom        = "ugnot"
	witnessExitDelaySeconds = 24 * 60 * 60
	maxOperatorLength       = 64
)

var witnessBond int64 = 100_000_000
var witnesses = make(map[[32]byte]Witness)

// Witness records who deposited the bond and when it can be reclaimed.
type Witness struct {
	Owner         address
	Operator      string
	Bond          int64
	WithdrawAfter int64 // Unix seconds, or zero while active.
}

// RegisterWitness registers a public key and takes the exact bond in ugnot.
func RegisterWitness(cur realm, pubkey [32]byte, operator string) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("witness registration requires a direct wallet call")
	}
	if !utf8.ValidString(operator) || utf8.RuneCountInString(operator) > maxOperatorLength {
		panic("operator must be valid UTF-8 and at most 64 characters")
	}
	if _, exists := witnesses[pubkey]; exists {
		panic("witness key is already registered")
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != witnessBondDenom || sent[0].Amount != witnessBond {
		panic("send the exact witness bond in ugnot")
	}
	runtime.AssertOriginCall()
	witnesses[pubkey] = Witness{Owner: caller.Address(), Operator: operator, Bond: sent[0].Amount}
}

// GetWitness returns the public registration and whether it exists.
func GetWitness(pubkey [32]byte) (Witness, bool) {
	witness, exists := witnesses[pubkey]
	return witness, exists
}

// RequestWitnessExit marks a witness inactive and starts the bond withdrawal delay.
func RequestWitnessExit(cur realm, pubkey [32]byte) {
	witness := ownedWitness(pubkey, cur.Previous())
	if witness.WithdrawAfter != 0 {
		panic("witness exit already requested")
	}
	runtime.AssertOriginCall()
	witness.WithdrawAfter = time.Now().Unix() + witnessExitDelaySeconds
	witnesses[pubkey] = witness
}

// WithdrawWitnessBond returns the deposited bond after the exit delay.
func WithdrawWitnessBond(cur realm, pubkey [32]byte) {
	witness := ownedWitness(pubkey, cur.Previous())
	if witness.WithdrawAfter == 0 || time.Now().Unix() < witness.WithdrawAfter {
		panic("witness bond is not withdrawable yet")
	}

	runtime.AssertOriginCall()
	delete(witnesses, pubkey)
	coins := chain.NewCoins(chain.NewCoin(witnessBondDenom, witness.Bond))
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), witness.Owner, coins)
}

func ownedWitness(pubkey [32]byte, caller realm) Witness {
	if !caller.IsUserCall() {
		panic("witness exit requires a direct wallet call")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("witness exit does not accept a payment")
	}
	witness, exists := witnesses[pubkey]
	if !exists || witness.Owner != caller.Address() {
		panic("witness registration is not owned by caller")
	}
	return witness
}
