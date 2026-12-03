// Package gate ("Guildgate") is an independent application realm that
// consumes Guildmark. It keeps its own state (an access list) and admits a
// contributor only if Guildmark currently reports them as verified for a
// guild. Access is re-checked against Guildmark on every read, so an
// upstream revocation suspends access immediately, without any action in
// this realm.
//
// Guildgate holds no special permission in Guildmark: it only uses the
// public, non-crossing read interface (IsVerified, GetAttestation,
// AttestationStatus).
package gate

import (
	"chain"
	"chain/runtime"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g13rr8kk06y08jdyja86m80a8herg4zpr084rtep/registry"
)

type member struct {
	guildID      string
	addr         address
	joinedAt     time.Time
	joinedH      int64
	proofAttests []int // valid attestation IDs observed at join time
}

// members: guildID + "|" + address -> *member. Append-only from this realm's
// side; the live status always comes from Guildmark.
var members = avl.NewTree()

// Join admits the caller to the guild's access list. It performs a
// cross-realm read of Guildmark and refuses callers who are not currently
// verified.
func Join(cur realm, guildID string) {
	caller := cur.Previous().Address()
	if _, ok := registry.GetGuild(guildID); !ok {
		panic("guild not found in Guildmark: " + guildID)
	}
	if !registry.IsVerified(guildID, caller) {
		panic("not verified by Guildmark for guild " + guildID)
	}
	key := guildID + "|" + caller.String()
	if members.Has(key) {
		panic("already joined")
	}
	members.Set(key, &member{
		guildID:      guildID,
		addr:         caller,
		joinedAt:     time.Now(),
		joinedH:      runtime.ChainHeight(),
		proofAttests: registry.ValidAttestationIDs(guildID, caller),
	})
	chain.Emit("GateJoined", "guild", guildID, "member", caller.String())
}

// HasAccess reports whether addr joined the guild's access list AND is still
// verified in Guildmark right now.
func HasAccess(guildID string, addr address) bool {
	return members.Has(guildID+"|"+addr.String()) && registry.IsVerified(guildID, addr)
}

// IsJoined reports whether addr is on the access list, regardless of its
// current upstream status.
func IsJoined(guildID string, addr address) bool {
	return members.Has(guildID + "|" + addr.String())
}

// CheckVerified is a pass-through cross-realm read of Guildmark.
func CheckVerified(guildID string, addr address) bool {
	return registry.IsVerified(guildID, addr)
}

// InspectAttestation reads an attestation from Guildmark and returns its
// current status ("valid", "revoked", or "unknown"), contributor and issuer.
func InspectAttestation(id int) (status string, contributor, issuer address, revocationReason string) {
	v, ok := registry.GetAttestation(id)
	if !ok {
		return "unknown", "", "", ""
	}
	return v.Status, v.Contributor, v.Issuer, v.RevocationReason
}

// MemberCount returns the number of access-list entries.
func MemberCount() int {
	return members.Size()
}
