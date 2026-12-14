package proofpass

import (
	"time"

	"gno.land/p/nt/avl/v0"
)

// All read functions return copies; internal trees and pointers never leave
// the realm.

// Admin returns the registry admin address.
func Admin() address { return admin }

// GetProfile returns a copy of a profile.
func GetProfile(addr address) (Profile, bool) {
	v := profiles.Get(addr.String())
	if v == nil {
		return Profile{}, false
	}
	return *(v.(*Profile)), true
}

// GetIssuer returns a copy of an issuer entry.
func GetIssuer(addr address) (Issuer, bool) {
	v := issuers.Get(addr.String())
	if v == nil {
		return Issuer{}, false
	}
	return *(v.(*Issuer)), true
}

// GetAttestation returns a copy of a record and its validity computed now.
func GetAttestation(id uint64) (Attestation, Validity, bool) {
	a := getAttestation(id)
	if a == nil {
		return Attestation{}, Validity{Reason: ReasonNoRecord}, false
	}
	return *a, validityOf(a, time.Now().Unix()), true
}

// ListAttestations returns records whose subject is addr, newest first.
// cursor is an exclusive upper bound on ID (0 = start from the newest);
// next is the cursor for the following page, or 0 when there are no more.
func ListAttestations(addr address, cursor uint64, limit int) (items []Attestation, next uint64) {
	return listIndex(&bySubject, addr, cursor, limit)
}

// ListIssued returns records created by issuer addr, newest first.
func ListIssued(addr address, cursor uint64, limit int) (items []Attestation, next uint64) {
	return listIndex(&byIssuer, addr, cursor, limit)
}

// ListIssuers returns issuers ordered by address. cursor is an exclusive lower
// bound ("" = from the start); next is "" when there are no more.
func ListIssuers(cursor string, limit int) (items []Issuer, next string) {
	limit = clampLimit(limit)
	start := ""
	if cursor != "" {
		start = cursor + "\x00" // first key strictly after cursor
	}
	issuers.Iterate(start, "", func(key string, v any) bool {
		if len(items) == limit {
			next = items[len(items)-1].Address.String()
			return true
		}
		items = append(items, *(v.(*Issuer)))
		return false
	})
	return items, next
}

// HasValidCredential is the composable verification primitive: true only if
// subject holds an Active, unexpired credential of kind from issuer, and the
// issuer is currently admitted.
func HasValidCredential(subject, issuer address, kind string) bool {
	ok, _, _ := CheckCredential(subject, issuer, kind)
	return ok
}

// CheckCredential is HasValidCredential with a machine-readable reason and the
// ID of the evaluated record (0 if none).
func CheckCredential(subject, issuer address, kind string) (valid bool, reason string, id uint64) {
	a := latestFor(comboKey(subject, issuer, kind))
	if a == nil {
		return false, ReasonNoRecord, 0
	}
	v := validityOf(a, time.Now().Unix())
	return v.Valid, v.Reason, a.ID
}

// Stats returns aggregate counters.
func Stats() (profilesN, issuersN, attestationsN, accepted, revoked int) {
	return profiles.Size(), issuers.Size(), attestations.Size(), acceptedCount, revokedCount
}

func validityOf(a *Attestation, now int64) Validity {
	switch a.Status {
	case StatusPending:
		return Validity{false, ReasonPending}
	case StatusDeclined:
		return Validity{false, ReasonDeclined}
	case StatusCancelled:
		return Validity{false, ReasonCancelled}
	case StatusRevoked:
		return Validity{false, ReasonRevoked}
	}
	if a.IsExpired(now) {
		return Validity{false, ReasonExpired}
	}
	v := issuers.Get(a.Issuer.String())
	if v == nil {
		return Validity{false, ReasonIssuerUnknown}
	}
	if !v.(*Issuer).Active {
		return Validity{false, ReasonIssuerSuspended}
	}
	return Validity{true, ReasonValid}
}

func listIndex(idx *avl.Tree, addr address, cursor uint64, limit int) (items []Attestation, next uint64) {
	limit = clampLimit(limit)
	prefix := addr.String() + "/"
	start := prefix
	end := prefix + "~" // '~' sorts after every digit; ReverseIterate end is inclusive
	if cursor > 0 {
		if cursor == 1 {
			return nil, 0
		}
		end = prefix + idKey(cursor-1)
	}
	idx.ReverseIterate(start, end, func(key string, _ any) bool {
		id := parseIDKey(key[len(prefix):])
		if len(items) == limit {
			next = items[len(items)-1].ID
			return true
		}
		if a := getAttestation(id); a != nil {
			items = append(items, *a)
		}
		return false
	})
	return items, next
}

func parseIDKey(s string) uint64 {
	var n uint64
	for i := 0; i < len(s); i++ {
		n = n*10 + uint64(s[i]-'0')
	}
	return n
}
