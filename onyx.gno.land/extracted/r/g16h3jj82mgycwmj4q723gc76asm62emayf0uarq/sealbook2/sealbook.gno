// Package sealbook2 is Sealbook, a public notary on Gno.land.
//
// Anyone can Record the sha256 fingerprint of a file (the file stays off
// chain), and anyone can Attest a short claim about an address or a
// fingerprint. Issuers can Revoke their own attestations; revoked entries stay
// visible with the height at which they were withdrawn. Every entry is stamped
// with the caller and the block height, and gnoweb renders a verification page
// per fingerprint, per issuer and per attestation.
//
// The rules live in the pure package gno.land/p/g16h3jj82mgycwmj4q723gc76asm62emayf0uarq/sealbook2;
// this realm holds the state, the public entry points and Render.
package sealbook2

import (
	"chain/runtime"

	sb "gno.land/p/g16h3jj82mgycwmj4q723gc76asm62emayf0uarq/sealbook2"
)

var book = sb.NewBook()

// Record notarises the sha256 hex digest hash (64 lowercase hex chars) with an
// optional one-line note (max 140 bytes). The same caller cannot record the
// same hash twice; different callers can. Returns the record id.
func Record(cur realm, hash, note string) int {
	caller := cur.Previous().Address()
	id, err := book.Record(caller, hash, note, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	return id
}

// Attest stores the caller's claim (one line, max 80 bytes) about subject,
// which is a g1 address or a sha256 hex digest. Returns the attestation id.
func Attest(cur realm, subject, claim string) int {
	caller := cur.Previous().Address()
	id, err := book.Attest(caller, subject, claim, runtime.ChainHeight())
	if err != nil {
		panic(err.Error())
	}
	return id
}

// Revoke withdraws attestation id. Only its issuer can do this, once. The
// attestation is kept and shown as REVOKED with the revocation height.
func Revoke(cur realm, id int) {
	caller := cur.Previous().Address()
	if err := book.Revoke(caller, id, runtime.ChainHeight()); err != nil {
		panic(err.Error())
	}
}

// Status returns "VALID", "REVOKED" or "UNKNOWN" for attestation id, so other
// realms and off-chain tools can check an attestation with one query.
func Status(id int) string {
	a, ok := book.Attestation(id)
	if !ok {
		return "UNKNOWN"
	}
	return a.Status()
}

// RecordCount returns how many addresses have recorded hash (O(1)).
func RecordCount(hash string) int {
	return book.CountRecordsOf(hash)
}
