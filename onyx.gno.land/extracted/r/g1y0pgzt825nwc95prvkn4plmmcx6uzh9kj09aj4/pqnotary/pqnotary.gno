// Package pqnotary records signed statements that stay checkable: identity
// X, holding key K, stated "I attest document H" at block height B.
//
// Each attestation passes through pqid.Authorize, so it is signed by the
// identity's post-quantum key for this realm, with a nonce and a deadline.
// Anyone may submit it. The record keeps the key ID that signed, so a later
// rotation or revocation does not change what was attested or by which key.
package pqnotary

import (
	"chain"
	"chain/runtime"
	"strconv"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid"
)

// MaxNote bounds the short note stored with an attestation, in bytes.
const MaxNote = 140

// attestation keeps what pqid verified (nonce, epoch, key ID) and the
// deadline, so AttestationMessage can rebuild the signed bytes later; the
// signature itself is in the transaction, in the block at height.
type attestation struct {
	id       string
	key      string // pqid key ID that signed
	height   int64
	hash     string // 64 lower-case hex digits
	note     string
	nonce    uint64 // this realm's pqid nonce for id that the signature used
	epoch    uint64 // id's epoch when it signed
	deadline int64  // the signed deadline
}

var (
	selfPath string
	all      *avl.Tree // seq -> *attestation, every attestation
	byHash   *avl.Tree // hash -> *avl.Tree(seq -> *attestation)
	byID     *avl.Tree // id -> *avl.Tree(seq -> *attestation)
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	all, byHash, byID = avl.NewTree(), avl.NewTree(), avl.NewTree()
}

// Attest records that identity id attests docHash (hex SHA-256 of the
// document, computed off chain) with a short note. sig is by the identity's
// current key over DigestAttest(id, docHash, note, deadline). Anyone may
// submit it.
func Attest(cur realm, id string, docHash string, note string, deadline int64, sig []byte) {
	payload := attestPayload(docHash, note)
	nonce, epoch, key := pqid.Authorize(cross(cur), id, deadline, payload, sig)

	a := &attestation{id: id, key: key, height: runtime.ChainHeight(), hash: docHash, note: note,
		nonce: nonce, epoch: epoch, deadline: deadline}
	seq := seqKey(all.Size())
	all.Set(seq, a)
	index(byHash, docHash, seq, a)
	index(byID, id, seq, a)
	chain.Emit("PQAttest", "id", id, "hash", docHash, "key", key)
}

// DigestAttest returns the pqid message (base64) that id's key signs for
// Attest(id, docHash, note, deadline).
func DigestAttest(id string, docHash string, note string, deadline int64) string {
	return pqid.DigestAuthorize(selfPath, id, deadline, attestPayload(docHash, note))
}

// AttestationMessage returns, base64-encoded, the exact message the
// identity's key signed for attestation n (0 for the first), rebuilt by
// pqid from the stored nonce, epoch, deadline, hash and note, even after the
// identity has rotated. With the signature from the attestation's
// transaction (in the block at its height), anyone can re-verify it.
func AttestationMessage(n int) string {
	a, ok := all.Get(seqKey(n)).(*attestation)
	if !ok {
		panic("pqnotary: no attestation " + strconv.Itoa(n))
	}
	return pqid.AuthorizedMessage(selfPath, a.id, a.epoch, a.nonce, a.deadline, "attest|"+a.hash+"|"+a.note)
}

// attestPayload returns "attest|<hash>|<note>". The hash has a fixed length
// and the note is the last field, so a "|" in the note cannot move bytes
// into another field.
func attestPayload(docHash, note string) string {
	if !isHash(docHash) {
		panic("pqnotary: document hash must be 64 lower-case hex digits (SHA-256)")
	}
	if len(note) > MaxNote || !utf8.ValidString(note) {
		panic("pqnotary: note must be valid UTF-8 of at most " + strconv.Itoa(MaxNote) + " bytes")
	}
	for _, r := range note {
		if r < 0x20 || r == 0x7f {
			panic("pqnotary: note must not contain control characters")
		}
	}
	return "attest|" + docHash + "|" + note
}

func isHash(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		if !(s[i] >= '0' && s[i] <= '9' || s[i] >= 'a' && s[i] <= 'f') {
			return false
		}
	}
	return true
}

func index(t *avl.Tree, k, seq string, a *attestation) {
	sub, ok := t.Get(k).(*avl.Tree)
	if !ok {
		sub = avl.NewTree()
		t.Set(k, sub)
	}
	sub.Set(seq, a)
}

func seqKey(n int) string {
	s := strconv.Itoa(n)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}
