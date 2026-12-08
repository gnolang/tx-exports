// Package countersign is a public registry of documents that several
// parties sign on chain.
//
// Register the SHA-256 fingerprint of a file (a contract, an invoice, a
// release, minutes of a meeting), name who must sign, and share the link.
// Each signer hashes their own copy and signs with that hash, so a
// signature always refers to the exact bytes everyone agreed on. Anyone
// can later check a file by its hash, with no wallet.
package countersign

import (
	"chain"
	"chain/runtime"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1shnjmflklgrvzdajccprv4cxd2zhxk79hlvk3n/cosign"
)

const MaxSignDays = 365

var (
	docs     avl.Tree // id key -> *cosign.Document
	byDigest avl.Tree // digest -> []int
	byAddr   avl.Tree // address -> []int (owner, creator or signer)
	lastID   int
)

func idKey(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func index(tree *avl.Tree, key string, id int) {
	var ids []int
	if v := tree.Get(key); v != nil {
		ids = v.([]int)
	}
	for _, x := range ids {
		if x == id {
			return
		}
	}
	tree.Set(key, append(ids, id))
}

func mustGet(id int) *cosign.Document {
	v := docs.Get(idKey(id))
	if v == nil {
		panic("document " + strconv.Itoa(id) + " not found")
	}
	return v.(*cosign.Document)
}

func check(err error) {
	if err != nil {
		panic(err.Error())
	}
}

// Register records a new document and returns its id.
//
//   - digest: SHA-256 of the file, hex (an optional "sha256:" prefix is fine)
//   - title: short public label, up to 80 characters
//   - note: optional public note, up to 280 characters
//   - signers: addresses that must sign, separated by commas or spaces
//   - signDays: days the signers have to answer; 0 means no deadline
func Register(cur realm, digest, title, note, signers string, signDays int) int {
	caller := cur.Previous().Address()
	if signDays < 0 || signDays > MaxSignDays {
		panic("signDays must be between 0 and 365")
	}
	list, err := cosign.ParseSigners(signers)
	check(err)

	now := time.Now()
	var deadline time.Time
	if signDays > 0 {
		deadline = now.Add(time.Duration(signDays) * 24 * time.Hour)
	}
	id := lastID + 1
	doc, err := cosign.New(id, digest, title, note, caller, list, now, runtime.ChainHeight(), deadline)
	check(err)
	lastID = id

	docs.Set(idKey(id), doc)
	index(&byDigest, doc.Digest, id)
	index(&byAddr, caller.String(), id)
	for _, s := range list {
		index(&byAddr, s.String(), id)
	}
	chain.Emit("Registered", "id", strconv.Itoa(id), "digest", doc.Digest, "owner", caller.String())
	return id
}

// Sign adds the caller's signature to document id. digest must be the
// SHA-256 of the caller's own copy of the file.
func Sign(cur realm, id int, digest string) string {
	caller := cur.Previous().Address()
	doc := mustGet(id)
	now := time.Now()
	check(doc.Sign(caller, digest, now, runtime.ChainHeight()))
	st := doc.StatusAt(now)
	chain.Emit("Signed", "id", strconv.Itoa(id), "signer", caller.String(), "status", st.String())
	return st.String()
}

// Decline records that the caller will not sign document id.
func Decline(cur realm, id int, reason string) string {
	caller := cur.Previous().Address()
	doc := mustGet(id)
	check(doc.Decline(caller, reason, time.Now(), runtime.ChainHeight()))
	chain.Emit("Declined", "id", strconv.Itoa(id), "signer", caller.String())
	return cosign.Declined.String()
}

// Revoke withdraws document id. Only its owner can do this. The record and
// any signatures remain public.
func Revoke(cur realm, id int, reason string) string {
	caller := cur.Previous().Address()
	doc := mustGet(id)
	check(doc.Revoke(caller, reason, time.Now(), runtime.ChainHeight()))
	chain.Emit("Revoked", "id", strconv.Itoa(id), "owner", caller.String())
	return cosign.Revoked.String()
}

// TransferOwnership hands document id to a new owner.
func TransferOwnership(cur realm, id int, newOwner address) {
	caller := cur.Previous().Address()
	doc := mustGet(id)
	check(doc.Transfer(caller, newOwner, time.Now(), runtime.ChainHeight()))
	index(&byAddr, newOwner.String(), id)
	chain.Emit("Transferred", "id", strconv.Itoa(id), "from", caller.String(), "to", newOwner.String())
}

// Read-only API, usable by other realms.

// StatusOf returns the current status of document id.
func StatusOf(id int) string {
	return mustGet(id).StatusAt(time.Now()).String()
}

// IsFullySigned reports whether document id has every signature and is not
// revoked.
func IsFullySigned(id int) bool {
	v := docs.Get(idKey(id))
	if v == nil {
		return false
	}
	return v.(*cosign.Document).StatusAt(time.Now()) == cosign.Complete
}

// HasSigned reports whether addr signed document id.
func HasSigned(id int, addr address) bool {
	v := docs.Get(idKey(id))
	if v == nil {
		return false
	}
	a := v.(*cosign.Document).AnswerOf(addr)
	return a != nil && a.Signed
}

// Lookup returns the ids of every document registered with this digest.
func Lookup(digest string) []int {
	d, err := cosign.NormalizeDigest(digest)
	if err != nil {
		return nil
	}
	v := byDigest.Get(d)
	if v == nil {
		return nil
	}
	ids := v.([]int)
	out := make([]int, len(ids))
	copy(out, ids)
	return out
}

// Count returns the number of registered documents.
func Count() int { return lastID }
