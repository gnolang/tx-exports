// Package proofpass is a composable on-chain credential protocol.
//
// Admitted issuers offer non-transferable attestations to holders, holders
// accept or decline them, issuers can cancel pending offers and revoke their
// own active credentials, and any realm can verify a credential with
// HasValidCredential. Records are never deleted.
//
// Trust model: a valid record proves that a specific issuer address made the
// attestation and that the registry admin currently admits that issuer. It does
// not prove the truth of external events, a real-world identity, or a degree.
package proofpass

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	ErrNotAdmin          = "proofpass: caller is not the registry admin"
	ErrProfileExists     = "proofpass: profile already exists for caller"
	ErrNoProfile         = "proofpass: profile not found"
	ErrIssuerExists      = "proofpass: issuer already registered"
	ErrIssuerNotFound    = "proofpass: issuer not found"
	ErrIssuerInactive    = "proofpass: issuer is not active"
	ErrSelfIssue         = "proofpass: issuer cannot attest to itself"
	ErrDuplicate         = "proofpass: a live offer or active credential already exists for this subject, issuer and kind"
	ErrExpiryInPast      = "proofpass: expiresAt must be in the future or 0"
	ErrNotFound          = "proofpass: attestation not found"
	ErrNotSubject        = "proofpass: only the subject can respond to this offer"
	ErrNotIssuer         = "proofpass: only the issuing address can do this"
	ErrNotPending        = "proofpass: attestation is not pending"
	ErrNotActive         = "proofpass: attestation is not active"
	ErrOfferExpired      = "proofpass: offer has expired"
	ErrSameAdmin         = "proofpass: new admin equals current admin"
	ErrIssuerNoChange    = "proofpass: issuer already has this status"
	ErrInvalidAdminInput = "proofpass: new admin is not a valid address"
	ErrAdminSet          = "proofpass: admin is already set"
)

var (
	admin address // registry admin; set to the deployer at init

	profiles     avl.Tree // owner address -> *Profile
	issuers      avl.Tree // issuer address -> *Issuer
	attestations avl.Tree // idKey(id) -> *Attestation
	bySubject    avl.Tree // subject + "/" + idKey(id) -> nil
	byIssuer     avl.Tree // issuer + "/" + idKey(id) -> nil
	byCombo      avl.Tree // subject|issuer|kind -> latest id (uint64)

	lastID        uint64
	acceptedCount int // offers ever accepted
	revokedCount  int
)

func init() {
	// addpkg is always signed by a user; the deployer becomes the admin.
	admin = unsafe.OriginCaller()
}

// ---------------------------------------------------------------- profiles

// CreateProfile creates the caller's public profile. One per address.
func CreateProfile(cur realm, displayName, bio string) {
	caller := cur.Previous().Address()
	if profiles.Has(caller.String()) {
		panic(ErrProfileExists)
	}
	name := checkText("displayName", displayName, 1, MaxDisplayName)
	bio = checkText("bio", bio, 0, MaxBio)
	now := time.Now().Unix()
	profiles.Set(caller.String(), &Profile{
		Owner:       caller,
		DisplayName: name,
		Bio:         bio,
		CreatedAt:   now,
		UpdatedAt:   now,
	})
	chain.Emit("ProfileCreated", "owner", caller.String())
}

// UpdateProfile updates the caller's own public fields.
func UpdateProfile(cur realm, displayName, bio string) {
	caller := cur.Previous().Address()
	p := mustProfile(caller)
	name := checkText("displayName", displayName, 1, MaxDisplayName)
	bio = checkText("bio", bio, 0, MaxBio)
	p.DisplayName = name
	p.Bio = bio
	p.UpdatedAt = time.Now().Unix()
	chain.Emit("ProfileUpdated", "owner", caller.String())
}

// ---------------------------------------------------------------- issuers

// RegisterIssuer admits a new issuer. Admin only.
func RegisterIssuer(cur realm, addr address, name, website string) {
	assertAdmin(cur.Previous().Address())
	checkAddress("issuer", addr)
	if issuers.Has(addr.String()) {
		panic(ErrIssuerExists)
	}
	name = checkText("name", name, 1, MaxIssuerName)
	website = checkWebsite(website)
	now := time.Now().Unix()
	issuers.Set(addr.String(), &Issuer{
		Address:      addr,
		Name:         name,
		Website:      website,
		Active:       true,
		RegisteredAt: now,
		UpdatedAt:    now,
	})
	chain.Emit("IssuerRegistered", "issuer", addr.String())
}

// SetIssuerActive suspends (false) or restores (true) an issuer. Admin only.
// Records are untouched; verification of the issuer's credentials fails while
// suspended and recovers on restore.
func SetIssuerActive(cur realm, addr address, active bool) {
	assertAdmin(cur.Previous().Address())
	iss := mustIssuer(addr)
	if iss.Active == active {
		panic(ErrIssuerNoChange)
	}
	iss.Active = active
	iss.UpdatedAt = time.Now().Unix()
	chain.Emit("IssuerStatusChanged", "issuer", addr.String(), "active", strconv.FormatBool(active))
}

// TransferAdmin hands the registry admin role to another address. Admin only.
func TransferAdmin(cur realm, newAdmin address) {
	assertAdmin(cur.Previous().Address())
	if !newAdmin.IsValid() {
		panic(ErrInvalidAdminInput)
	}
	if newAdmin == admin {
		panic(ErrSameAdmin)
	}
	prev := admin
	admin = newAdmin
	chain.Emit("AdminTransferred", "from", prev.String(), "to", newAdmin.String())
}

// ClaimAdmin lets the caller become admin only while no admin exists. On-chain
// the deployer is set as admin in init (addpkg always has an origin caller), so
// this cannot be used to take over a deployed registry; it exists so the
// registry can never be left without an admin (e.g. when loaded as an import
// in a test environment where init has no origin caller).
func ClaimAdmin(cur realm) {
	if admin != "" {
		panic(ErrAdminSet)
	}
	admin = cur.Previous().Address()
	chain.Emit("AdminTransferred", "from", "", "to", admin.String())
}

// ---------------------------------------------------------------- attestations

// OfferAttestation creates a Pending attestation for an existing profile.
// The caller must be an active issuer. expiresAt is unix seconds, 0 = never.
func OfferAttestation(cur realm, subject address, kind, title, description, evidenceHash string, expiresAt int64) uint64 {
	caller := cur.Previous().Address()
	iss := mustIssuer(caller)
	if !iss.Active {
		panic(ErrIssuerInactive)
	}
	checkAddress("subject", subject)
	if !profiles.Has(subject.String()) {
		panic(ErrNoProfile)
	}
	if subject == caller {
		panic(ErrSelfIssue)
	}
	kind = checkKind(kind)
	title = checkText("title", title, 1, MaxTitle)
	description = checkText("description", description, 1, MaxDescription)
	evidenceHash = checkEvidenceHash(evidenceHash)
	now := time.Now().Unix()
	if expiresAt < 0 || (expiresAt != 0 && expiresAt <= now) {
		panic(ErrExpiryInPast)
	}
	ck := comboKey(subject, caller, kind)
	if prev := latestFor(ck); prev != nil && prev.isLive(now) {
		panic(ErrDuplicate)
	}

	lastID++
	id := lastID
	a := &Attestation{
		ID:           id,
		Subject:      subject,
		Issuer:       caller,
		Kind:         kind,
		Title:        title,
		Description:  description,
		EvidenceHash: evidenceHash,
		OfferedAt:    now,
		ExpiresAt:    expiresAt,
		Status:       StatusPending,
	}
	k := idKey(id)
	attestations.Set(k, a)
	bySubject.Set(subject.String()+"/"+k, nil)
	byIssuer.Set(caller.String()+"/"+k, nil)
	byCombo.Set(ck, id)
	iss.Issued++
	chain.Emit("AttestationOffered",
		"id", strconv.FormatUint(id, 10),
		"subject", subject.String(),
		"issuer", caller.String(),
		"kind", kind)
	return id
}

// AcceptAttestation turns the caller's own pending offer into an active credential.
func AcceptAttestation(cur realm, id uint64) {
	caller := cur.Previous().Address()
	a := mustAttestation(id)
	if a.Subject != caller {
		panic(ErrNotSubject)
	}
	if a.Status != StatusPending {
		panic(ErrNotPending)
	}
	now := time.Now().Unix()
	if a.IsExpired(now) {
		panic(ErrOfferExpired)
	}
	if !issuerActive(a.Issuer) {
		panic(ErrIssuerInactive)
	}
	a.Status = StatusActive
	a.AcceptedAt = now
	acceptedCount++
	emitStatus("AttestationAccepted", a)
}

// DeclineAttestation rejects the caller's own pending offer. Terminal.
func DeclineAttestation(cur realm, id uint64) {
	caller := cur.Previous().Address()
	a := mustAttestation(id)
	if a.Subject != caller {
		panic(ErrNotSubject)
	}
	if a.Status != StatusPending {
		panic(ErrNotPending)
	}
	a.Status = StatusDeclined
	a.ClosedAt = time.Now().Unix()
	emitStatus("AttestationDeclined", a)
}

// CancelOffer withdraws the caller's own pending offer. Terminal.
func CancelOffer(cur realm, id uint64) {
	caller := cur.Previous().Address()
	a := mustAttestation(id)
	if a.Issuer != caller {
		panic(ErrNotIssuer)
	}
	if a.Status != StatusPending {
		panic(ErrNotPending)
	}
	a.Status = StatusCancelled
	a.ClosedAt = time.Now().Unix()
	emitStatus("AttestationCancelled", a)
}

// RevokeAttestation revokes the caller's own active credential. Terminal; the
// record stays visible with status Revoked. A suspended issuer may still revoke.
func RevokeAttestation(cur realm, id uint64) {
	caller := cur.Previous().Address()
	a := mustAttestation(id)
	if a.Issuer != caller {
		panic(ErrNotIssuer)
	}
	if a.Status != StatusActive {
		panic(ErrNotActive)
	}
	a.Status = StatusRevoked
	a.RevokedAt = time.Now().Unix()
	revokedCount++
	emitStatus("AttestationRevoked", a)
}

// ---------------------------------------------------------------- helpers

func assertAdmin(caller address) {
	if caller != admin {
		panic(ErrNotAdmin)
	}
}

func mustProfile(addr address) *Profile {
	v := profiles.Get(addr.String())
	if v == nil {
		panic(ErrNoProfile)
	}
	return v.(*Profile)
}

func mustIssuer(addr address) *Issuer {
	v := issuers.Get(addr.String())
	if v == nil {
		panic(ErrIssuerNotFound)
	}
	return v.(*Issuer)
}

func getAttestation(id uint64) *Attestation {
	v := attestations.Get(idKey(id))
	if v == nil {
		return nil
	}
	return v.(*Attestation)
}

func mustAttestation(id uint64) *Attestation {
	a := getAttestation(id)
	if a == nil {
		panic(ErrNotFound)
	}
	return a
}

func issuerActive(addr address) bool {
	v := issuers.Get(addr.String())
	return v != nil && v.(*Issuer).Active
}

func latestFor(ck string) *Attestation {
	v := byCombo.Get(ck)
	if v == nil {
		return nil
	}
	return getAttestation(v.(uint64))
}

func comboKey(subject, issuer address, kind string) string {
	return subject.String() + "|" + issuer.String() + "|" + kind
}

// idKey zero-pads ids so that lexical order equals numeric order.
func idKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	const width = 20
	if len(s) >= width {
		return s
	}
	pad := make([]byte, width-len(s))
	for i := range pad {
		pad[i] = '0'
	}
	return string(pad) + s
}

func emitStatus(typ string, a *Attestation) {
	chain.Emit(typ,
		"id", strconv.FormatUint(a.ID, 10),
		"subject", a.Subject.String(),
		"issuer", a.Issuer.String(),
		"kind", a.Kind)
}
