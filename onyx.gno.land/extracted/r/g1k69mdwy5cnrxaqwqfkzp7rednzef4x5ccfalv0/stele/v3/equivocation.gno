package stele

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/g1k69mdwy5cnrxaqwqfkzp7rednzef4x5ccfalv0/stele/attest"
)

// Slash records a witness caught signing two versions of the same window.
type Slash struct {
	Witness     Witness // the registration, with the bond it lost
	CaptureID   uint64
	WindowStart int64
	Reporter    address
	At          int64 // Unix seconds
}

var slashedWitnesses = make(map[[32]byte]Slash)

// slashedBonds is the total of confiscated bonds. They stay in the realm.
var slashedBonds int64

// ReportEquivocation removes a registered witness and confiscates its bond
// when it signed two different versions of the same capture window. Anyone
// may report it, with a direct wallet call and no payment.
func ReportEquivocation(cur realm, captureID uint64, windowStart int64,
	pubkey [32]byte, versionA []byte, versionB []byte) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("equivocation report requires a direct wallet call")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("equivocation report does not accept a payment")
	}
	witness, exists := witnesses[pubkey]
	if !exists {
		panic("witness is not registered")
	}
	realmPath := cur.PkgPath()
	digestA := signedVersionDigest(realmPath, captureID, windowStart, pubkey, versionA, "A")
	digestB := signedVersionDigest(realmPath, captureID, windowStart, pubkey, versionB, "B")
	if digestA == digestB {
		panic("versions do not conflict")
	}
	runtime.AssertOriginCall()

	delete(witnesses, pubkey)
	if witness.WithdrawAfter == 0 {
		activeWitnessCount--
	}
	slashedWitnesses[pubkey] = Slash{
		Witness:     witness,
		CaptureID:   captureID,
		WindowStart: windowStart,
		Reporter:    caller.Address(),
		At:          time.Now().Unix(),
	}
	slashedBonds += witness.Bond
	chain.Emit("WitnessSlashed",
		"pubkey", hex.EncodeToString(pubkey[:]),
		"captureID", strconv.FormatUint(captureID, 10),
		"windowStart", strconv.FormatInt(windowStart, 10),
		"bond", strconv.FormatInt(witness.Bond, 10),
	)
}

// GetSlashedWitness returns the slash of a witness key and whether it exists.
func GetSlashedWitness(pubkey [32]byte) (Slash, bool) {
	slash, exists := slashedWitnesses[pubkey]
	return slash, exists
}

// signedVersionDigest checks one signed version and returns its digest.
func signedVersionDigest(realmPath string, captureID uint64, windowStart int64,
	pubkey [32]byte, raw []byte, name string) [32]byte {
	v, err := attest.ParseSignedVersion(raw)
	if err != nil {
		panic("version " + name + ": " + err.Error())
	}
	validateReceiptFields(v.Status, v.NormVersion, v.TextHash, "")
	digest, err := attest.Digest(runtime.ChainID(), realmPath, captureID, windowStart, v.Status, v.NormVersion, v.TextHash)
	if err != nil {
		panic("version " + name + ": " + err.Error())
	}
	if !attest.Verify(pubkey, digest, v.Signature) {
		panic("version " + name + ": invalid signature")
	}
	return digest
}
