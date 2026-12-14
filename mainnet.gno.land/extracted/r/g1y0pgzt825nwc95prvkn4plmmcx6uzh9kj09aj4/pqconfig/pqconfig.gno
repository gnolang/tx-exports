// Package pqconfig is an example of p/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqadmin: one configuration
// value whose admin is a pqid identity, not an account key.
//
// The first admin is set once after deployment, by Init, which only the
// deploying account may call: init() records the address that deployed the
// package (the previous realm during package initialisation), and Init
// refuses any other caller. So nobody can claim the role between deployment
// and Init, and the source holds no address. Until Init the realm has no
// admin and every admin call panics. The first admin must be an active pqid
// identity, a g1 address that has bound a key or a standalone pq1 ID. After
// Init the deployer's account has no power here; only the admin identity's
// post-quantum key can act, and signed requests may be submitted by anyone.
package pqconfig

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"unicode/utf8"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqadmin"
	"gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid"
)

// Role is the pqadmin role name signed in every admin payload of this realm.
const Role = "config"

const MaxMessage = 140

var (
	selfPath string
	deployer address        // the account that deployed this package; set in init
	admin    *pqadmin.Admin // nil until Init
	message  string
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	deployer = cur.Previous().Address()
}

// Init sets the first admin to the active pqid identity firstAdmin. It must
// be a direct call by the deploying account's master key, and works once.
func Init(cur realm, firstAdmin string) {
	caller := cur.Previous()
	if admin != nil {
		panic("pqconfig: already initialised")
	}
	if !caller.IsUserCall() || deployer == "" || caller.Address() != deployer {
		panic("pqconfig: only the deploying account may call Init, directly")
	}
	if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
		panic("pqconfig: Init must be signed by the deployer's master key, not a session key")
	}
	admin = pqadmin.New(Role, firstAdmin, pqid.KeyStateOf)
	chain.Emit("PQAdminChanged", "admin", admin.ID())
}

// auth binds pqid.Authorize to this realm for one call; see pqadmin.
func auth(cur realm) pqadmin.AuthorizeFunc {
	return func(id string, deadline int64, payload string, sig []byte) (uint64, uint64, string) {
		return pqid.Authorize(cross(cur), id, deadline, payload, sig)
	}
}

// SetMessage sets the configuration value; signed by the admin.
func SetMessage(cur realm, msg string, deadline int64, sig []byte) {
	action := setAction(msg)
	key := mustAdmin().Authorize(auth(cur), action, deadline, sig)
	message = msg
	chain.Emit("PQConfigSet", "admin", admin.ID(), "key", key)
}

// OfferAdmin offers the admin role to the active identity newID; signed by
// the current admin. The offer is void once the admin rotates or revokes
// its key, and expires after pqadmin.OfferWindow blocks.
func OfferAdmin(cur realm, newID string, deadline int64, sig []byte) {
	a := mustAdmin()
	a.Offer(auth(cur), pqid.KeyStateOf, newID, deadline, sig)
	to, seq, _, _, _, expires := a.PendingOffer()
	chain.Emit("PQAdminOffered", "to", to, "seq", strconv.FormatUint(seq, 10), "expires", strconv.FormatInt(expires, 10))
}

// CancelOffer withdraws the pending offer; signed by the current admin.
func CancelOffer(cur realm, deadline int64, sig []byte) {
	mustAdmin().CancelOffer(auth(cur), deadline, sig)
}

// AcceptAdmin completes a handover; signed by the pending identity.
func AcceptAdmin(cur realm, deadline int64, sig []byte) {
	mustAdmin().Accept(auth(cur), pqid.KeyStateOf, deadline, sig)
	chain.Emit("PQAdminChanged", "admin", admin.ID())
}

// Digest helpers: the pqid message (base64) to sign for each call.

func DigestSetMessage(msg string, deadline int64) string {
	a := mustAdmin()
	return pqid.DigestAuthorize(selfPath, a.ID(), deadline, a.ActionPayload(setAction(msg)))
}

func DigestOfferAdmin(newID string, deadline int64) string {
	a := mustAdmin()
	return pqid.DigestAuthorize(selfPath, a.ID(), deadline, a.OfferPayload(newID))
}

func DigestCancelOffer(deadline int64) string {
	a := mustAdmin()
	if a.Pending() == "" {
		panic("pqconfig: no pending offer")
	}
	to, seq, _, _, _, _ := a.PendingOffer()
	return pqid.DigestAuthorize(selfPath, a.ID(), deadline, a.CancelPayload(to, seq))
}

func DigestAcceptAdmin(deadline int64) string {
	a := mustAdmin()
	if why := a.OfferStatus(pqid.KeyStateOf); why != "" {
		panic("pqconfig: " + why)
	}
	to, seq, _, _, _, _ := a.PendingOffer()
	return pqid.DigestAuthorize(selfPath, to, deadline, a.AcceptPayload(a.ID(), seq))
}

// Admin returns the admin and pending identities ("" before Init).
func Admin() (id, pending string) {
	if admin == nil {
		return "", ""
	}
	return admin.ID(), admin.Pending()
}

// PendingOffer describes the pending offer (all zero without one): the
// identity it is for, its sequence number, the admin that made it with the
// epoch and key ID that signed, the last height at which it can be accepted,
// and "" if it can be accepted now or why not.
func PendingOffer() (to string, seq uint64, by string, epoch uint64, keyID string, expires int64, status string) {
	if admin == nil {
		return "", 0, "", 0, "", 0, "not initialised"
	}
	to, seq, by, epoch, keyID, expires = admin.PendingOffer()
	return to, seq, by, epoch, keyID, expires, admin.OfferStatus(pqid.KeyStateOf)
}

// Deployer returns the account that may call Init.
func Deployer() address { return deployer }

func Message() string { return message }

func mustAdmin() *pqadmin.Admin {
	if admin == nil {
		panic("pqconfig: not initialised; the deployer must call Init")
	}
	return admin
}

// setAction checks msg (one line of UTF-8 without control characters, at
// most MaxMessage bytes) and returns the action that is signed.
func setAction(msg string) string {
	if len(msg) > MaxMessage || !utf8.ValidString(msg) || strings.IndexFunc(msg, isControl) >= 0 {
		panic("pqconfig: message must be one line of UTF-8 without control characters, at most 140 bytes")
	}
	return "set-message|" + msg
}

func isControl(r rune) bool { return r < 0x20 || r == 0x7f }

// Render prints every value through sanitize.TableCell: the identity IDs
// can only be pqid IDs (checked active when set), but nothing on this page
// is printed raw, so not even the admin can inject markdown or HTML.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# pqconfig\n\nAn example of the `pqadmin` package: the admin is a pqid identity (role `" + Role + "`).\n\n")
	if admin == nil {
		b.WriteString("Not initialised: the deploying account has not called `Init` yet, so there is no admin.\n")
		return b.String()
	}
	pending := "none"
	if to, seq, _, epoch, keyID, expires := admin.PendingOffer(); to != "" {
		state := "open until height " + strconv.FormatInt(expires, 10)
		if why := admin.OfferStatus(pqid.KeyStateOf); why != "" {
			state = "cannot be accepted: " + why
		}
		pending = cell(to) + " (offer " + strconv.FormatUint(seq, 10) + ", signed by the admin's key " +
			cell(keyID) + " at epoch " + strconv.FormatUint(epoch, 10) + "; " + cell(state) + ")"
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| admin (full ID) | " + cell(admin.ID()) + " |\n")
	b.WriteString("| pending admin (full ID) | " + pending + " |\n")
	b.WriteString("| message | " + cell(message) + " |\n")
	return b.String()
}

func cell(s string) string { return sanitize.TableCell(s) }
