// Package pqadmin puts a realm's admin operations behind a pqid identity
// instead of an account key, with a two-step handover: the current admin
// offers the role to another identity, which must accept with its own
// signature. The admin can withdraw an offer that has not been accepted.
//
// A /p/ package cannot import gno.land/r/.../pqid, and only the realm itself
// can call pqid.Authorize as that realm. So the realm passes the calls in:
// the authorise call as a closure built inside its own crossing function,
// and pqid.KeyStateOf as a plain function:
//
//	func auth(cur realm) pqadmin.AuthorizeFunc {
//		return func(id string, deadline int64, payload string, sig []byte) (uint64, uint64, string) {
//			return pqid.Authorize(cross(cur), id, deadline, payload, sig)
//		}
//	}
//
//	admin.Offer(auth(cur), pqid.KeyStateOf, newID, deadline, sig)
//
// The closure is declared in the realm, so it runs as the realm, and pqid
// sees the realm as its caller. Neither function is ever stored: the closure
// captures cur, and the package keeps no reference to the registry.
//
// An offer is bound to the key that made it. It records the offering
// admin's identity, the epoch and key ID that pqid verified, a sequence
// number and an expiry height. Accept refuses it once that identity has
// rotated or revoked its key, or after the expiry: an attacker who signed an
// offer with a stolen admin key cannot have it accepted after the owner has
// rotated the key away. The acceptance names the offer's sequence number, so
// an acceptance signed for one offer cannot complete a later one.
//
// Every Admin has a role name, fixed when it is constructed, and every
// payload names it, so a realm that keeps two Admin values held by the same
// identity cannot have a signature for one used on the other. Payloads,
// signed through pqid (which adds chain, realm, identity, epoch, key, nonce
// and deadline):
//
//	"admin|" + role + "|" + action                         by the admin, for Authorize
//	"admin-offer|" + role + "|" + newID                    by the admin, for Offer
//	"admin-cancel|" + role + "|" + pending + "|" + seq     by the admin, for CancelOffer
//	"admin-accept|" + role + "|" + fromID + "|" + seq      by the offered identity, for Accept
//
// A role is 1 to 32 characters of a-z, 0-9 and "-", so it can never contain
// the "|" that ends it. IDs contain no "|", and seq is decimal.
package pqadmin

import (
	"chain/runtime"
	"strconv"
)

// AuthorizeFunc is pqid.Authorize bound to the calling realm. It returns the
// nonce, the epoch and the key ID it verified.
type AuthorizeFunc func(id string, deadline int64, payload string, sig []byte) (nonce uint64, epoch uint64, keyID string)

// KeyStateFunc is pqid.KeyStateOf: whether id is an identity with a usable
// key, its epoch and the ID of its current key.
type KeyStateFunc func(id string) (active bool, epoch uint64, keyID string)

// MaxRole is the longest role name.
const MaxRole = 32

// OfferWindow is how many blocks an offer stays open: one day at 3 s per
// block, as pqid's deadline window.
const OfferWindow = 28800

// offer is a pending handover, bound to the key that signed it.
type offer struct {
	to      string // the identity the role is offered to
	seq     uint64 // 1 for the first offer of this Admin, never reused
	by      string // the admin that offered it
	epoch   uint64 // that admin's epoch, as verified by pqid
	keyID   string // that admin's key ID, as verified by pqid
	expires int64  // last block height at which it can be accepted
}

// Admin holds the role name, the current admin identity and a pending offer.
type Admin struct {
	role    string
	id      string
	pending *offer
	offers  uint64 // offers made so far; the sequence number of the latest
}

// New returns an Admin for role whose first admin is the pqid identity id,
// which must be active.
func New(role, id string, keyState KeyStateFunc) *Admin {
	checkRole(role)
	if active, _, _ := keyState(id); !active {
		panic("pqadmin: first admin " + quote(id) + " is not an active pqid identity")
	}
	return &Admin{role: role, id: id}
}

// Role returns the role name signed in every payload.
func (a *Admin) Role() string { return a.role }

// ID returns the current admin identity.
func (a *Admin) ID() string { return a.id }

// Pending returns the identity the role was offered to, or "". The offer
// may have expired or been voided by a rotation; see OfferStatus.
func (a *Admin) Pending() string {
	if a.pending == nil {
		return ""
	}
	return a.pending.to
}

// PendingOffer describes the pending offer: who it is for, its sequence
// number (signed by the acceptance), the admin that made it with the epoch
// and key ID pqid verified, and the last height at which it can be
// accepted. All zero without an offer.
func (a *Admin) PendingOffer() (to string, seq uint64, by string, epoch uint64, keyID string, expires int64) {
	o := a.pending
	if o == nil {
		return "", 0, "", 0, "", 0
	}
	return o.to, o.seq, o.by, o.epoch, o.keyID, o.expires
}

// OfferStatus returns "" if the pending offer can be accepted now, or why
// not: none, expired, or the offering admin no longer holds the key that
// signed it.
func (a *Admin) OfferStatus(keyState KeyStateFunc) string {
	o := a.pending
	if o == nil {
		return "no pending offer"
	}
	if runtime.ChainHeight() > o.expires {
		return "the offer expired at height " + strconv.FormatInt(o.expires, 10)
	}
	active, epoch, keyID := keyState(o.by)
	if !active {
		return "the offering admin " + quote(o.by) + " is no longer active; the offer is void"
	}
	if epoch != o.epoch || keyID != o.keyID {
		return "the offering admin " + quote(o.by) + " has rotated its key since the offer; the offer is void"
	}
	return ""
}

// Authorize panics unless the current admin signed action. It returns the
// key ID that signed.
func (a *Admin) Authorize(auth AuthorizeFunc, action string, deadline int64, sig []byte) string {
	_, _, key := auth(a.id, deadline, a.ActionPayload(action), sig)
	return key
}

// Offer makes newID, which must be an active identity, the pending admin,
// replacing any earlier offer. It needs the current admin's signature, and
// records the epoch and key that signed it, a new sequence number and an
// expiry OfferWindow blocks ahead. The role moves only when newID accepts.
func (a *Admin) Offer(auth AuthorizeFunc, keyState KeyStateFunc, newID string, deadline int64, sig []byte) {
	if newID == "" || newID == a.id {
		panic("pqadmin: offer the role to another identity")
	}
	if active, _, _ := keyState(newID); !active {
		panic("pqadmin: " + quote(newID) + " is not an active pqid identity")
	}
	_, epoch, keyID := auth(a.id, deadline, a.OfferPayload(newID), sig)
	a.offers++
	a.pending = &offer{
		to: newID, seq: a.offers, by: a.id, epoch: epoch, keyID: keyID,
		expires: runtime.ChainHeight() + OfferWindow,
	}
}

// CancelOffer withdraws the pending offer. It needs the current admin's
// signature naming the pending identity and the offer's sequence number,
// so it cannot cancel a later offer.
func (a *Admin) CancelOffer(auth AuthorizeFunc, deadline int64, sig []byte) {
	o := a.pending
	if o == nil {
		panic("pqadmin: no pending offer")
	}
	auth(a.id, deadline, a.CancelPayload(o.to, o.seq), sig)
	a.pending = nil
}

// Accept makes the pending identity the admin. The offer must not have
// expired, and the admin that made it must still be active with the same
// epoch and key. It needs the pending identity's signature, naming the
// admin it takes over from and the offer's sequence number.
func (a *Admin) Accept(auth AuthorizeFunc, keyState KeyStateFunc, deadline int64, sig []byte) {
	if why := a.OfferStatus(keyState); why != "" {
		panic("pqadmin: " + why)
	}
	o := a.pending
	auth(o.to, deadline, a.AcceptPayload(a.id, o.seq), sig)
	a.id, a.pending = o.to, nil
}

// Payload builders, for the realm's digest helpers. Each names the role.

func (a *Admin) ActionPayload(action string) string { return "admin|" + a.role + "|" + action }
func (a *Admin) OfferPayload(newID string) string   { return "admin-offer|" + a.role + "|" + newID }
func (a *Admin) CancelPayload(pending string, seq uint64) string {
	return "admin-cancel|" + a.role + "|" + pending + "|" + strconv.FormatUint(seq, 10)
}

func (a *Admin) AcceptPayload(fromID string, seq uint64) string {
	return "admin-accept|" + a.role + "|" + fromID + "|" + strconv.FormatUint(seq, 10)
}

func checkRole(role string) {
	if role == "" || len(role) > MaxRole {
		panic("pqadmin: role must be 1 to 32 characters of a-z, 0-9 and -")
	}
	for i := 0; i < len(role); i++ {
		c := role[i]
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			panic("pqadmin: role must be 1 to 32 characters of a-z, 0-9 and -")
		}
	}
}

func quote(s string) string {
	if len(s) > 70 {
		s = s[:70] + "..."
	}
	return strconv.Quote(s)
}
