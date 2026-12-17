package stele

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1k69mdwy5cnrxaqwqfkzp7rednzef4x5ccfalv0/stele/attest"
)

// dissentPeriod bounds when a dissent is accepted, in seconds after the
// window starts. A receipt can be certified until windowStart + 600, so
// witnesses have most of an hour to see it and dissent.
const dissentPeriod = 3600

// Dissent is what one active witness signed for a window when it disagreed
// with the certified receipt.
type Dissent struct {
	Status      uint8
	NormVersion string
	TextHash    [32]byte
	Attestation []byte // pubkey (32) || signature (64)
}

// SubmitAttestation records the signed observation of an active witness that
// disagrees with the certified receipt of the same capture and window.
func SubmitAttestation(cur realm, captureID uint64, windowStart int64,
	status uint8, normVersion string, textHash [32]byte, attestation []byte) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("attestation submission requires a direct wallet call")
	}
	if len(unsafe.OriginSend()) != 0 {
		panic("attestation submission does not accept a payment")
	}
	receipt := getReceipt(captureID, windowStart)
	validateReceiptFields(status, normVersion, textHash, "")
	if receipt.Status == status && receipt.NormVersion == normVersion && receipt.TextHash == textHash {
		panic("attestation agrees with the certified receipt")
	}
	if time.Now().Unix()-windowStart >= dissentPeriod {
		panic("dissent period of this window is over")
	}
	if len(attestation) != 96 {
		panic("attestation must be one 96-byte block")
	}
	var key [32]byte
	var signature [64]byte
	copy(key[:], attestation[:32])
	copy(signature[:], attestation[32:])
	if !isActiveWitness(key) {
		panic("attestation is not from an active witness")
	}
	if containsKey(receipt.Attestations, key) {
		panic("witness signed the certified receipt")
	}
	for _, d := range receipt.Dissents {
		if containsKey(d.Attestation, key) {
			panic("witness already dissented on this receipt")
		}
	}
	digest, err := attest.Digest(runtime.ChainID(), cur.PkgPath(), captureID, windowStart, status, normVersion, textHash)
	if err != nil {
		panic(err.Error())
	}
	if !attest.Verify(key, digest, signature) {
		panic("invalid attestation signature")
	}
	runtime.AssertOriginCall()

	receipt.Dissents = append(receipt.Dissents, Dissent{
		Status:      status,
		NormVersion: normVersion,
		TextHash:    textHash,
		Attestation: append([]byte(nil), attestation...),
	})
	chain.Emit("DissentRecorded",
		"id", strconv.FormatUint(captureID, 10),
		"windowStart", strconv.FormatInt(windowStart, 10),
		"status", strconv.Itoa(int(status)),
		"textHash", hex.EncodeToString(textHash[:]),
		"witness", hex.EncodeToString(key[:]),
	)
}

// Dissents lists the dissents recorded against a certified receipt, in the
// order they were submitted, one line per dissent as described in
// docs/CONTRACT.md.
func Dissents(captureID uint64, windowStart int64) string {
	receipt := getReceipt(captureID, windowStart)
	var b strings.Builder
	for _, d := range receipt.Dissents {
		b.WriteString(strings.Join([]string{
			strconv.Itoa(int(d.Status)),
			d.NormVersion,
			hex.EncodeToString(d.TextHash[:]),
			hex.EncodeToString(d.Attestation),
		}, " "))
		b.WriteByte('\n')
	}
	return b.String()
}

// containsKey reports whether a run of 96-byte attestation blocks has key.
func containsKey(attestations []byte, key [32]byte) bool {
	for i := 0; i+96 <= len(attestations); i += 96 {
		if string(attestations[i:i+32]) == string(key[:]) {
			return true
		}
	}
	return false
}
