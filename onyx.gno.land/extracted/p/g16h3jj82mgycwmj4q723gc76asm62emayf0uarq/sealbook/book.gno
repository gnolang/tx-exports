// Package sealbook is the pure logic behind the Sealbook notary realm.
//
// A Book keeps two kinds of entries:
//
//   - Records: "address X saw document H at block height N". H is a sha256
//     hex digest; the document itself never goes on chain. One record per
//     (hash, caller); different callers may record the same hash.
//   - Attestations: "issuer X claims C about subject S", where S is a g1
//     address or a sha256 digest. Only the issuer can revoke one, and a
//     revoked attestation is kept (with the revocation height), never deleted.
//
// Book has no access to the chain: callers pass the caller address and the
// block height in, which keeps everything deterministic and unit-testable.
package sealbook

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

// Record is one notarised hash.
type Record struct {
	ID     int
	Hash   string
	Note   string
	By     address
	Height int64
}

// Attestation is one claim by an issuer about a subject.
type Attestation struct {
	ID            int
	Issuer        address
	Subject       string
	Kind          SubjectKind
	Claim         string
	Height        int64
	Revoked       bool
	RevokedHeight int64
}

// Status is "VALID" or "REVOKED".
func (a *Attestation) Status() string {
	if a.Revoked {
		return "REVOKED"
	}
	return "VALID"
}

// Book is the notary's state. The zero value is not usable; call NewBook.
type Book struct {
	records   *avl.Tree // padded id -> *Record
	attests   *avl.Tree // padded id -> *Attestation
	seen      *avl.Tree // hash + "/" + caller -> record id
	bySubject *avl.Tree // hash or address -> *index
	byIssuer  *avl.Tree // address -> *index
	lastRec   int
	lastAtt   int
	revoked   int
}

// index lists the record and attestation ids attached to one key.
type index struct {
	Records []int
	Attests []int
}

// NewBook returns an empty Book.
func NewBook() *Book {
	return &Book{
		records:   avl.NewTree(),
		attests:   avl.NewTree(),
		seen:      avl.NewTree(),
		bySubject: avl.NewTree(),
		byIssuer:  avl.NewTree(),
	}
}

func key(id int) string {
	s := strconv.Itoa(id)
	for len(s) < 10 {
		s = "0" + s
	}
	return s
}

func (b *Book) subject(s string) *index {
	if v := b.bySubject.Get(s); v != nil {
		return v.(*index)
	}
	idx := &index{}
	b.bySubject.Set(s, idx)
	return idx
}

func (b *Book) issuer(a address) *index {
	if v := b.byIssuer.Get(string(a)); v != nil {
		return v.(*index)
	}
	idx := &index{}
	b.byIssuer.Set(string(a), idx)
	return idx
}

// Record notarises hash for caller at height and returns the new record id.
func (b *Book) Record(caller address, hash, note string, height int64) (int, error) {
	if !caller.IsValid() {
		return 0, ErrBadCaller
	}
	if err := ValidateHash(hash); err != nil {
		return 0, err
	}
	n, err := ValidateNote(note)
	if err != nil {
		return 0, err
	}
	dk := hash + "/" + string(caller)
	if b.seen.Has(dk) {
		return 0, ErrDuplicate
	}
	b.lastRec++
	r := &Record{ID: b.lastRec, Hash: hash, Note: n, By: caller, Height: height}
	b.records.Set(key(r.ID), r)
	b.seen.Set(dk, r.ID)
	s := b.subject(hash)
	s.Records = append(s.Records, r.ID)
	i := b.issuer(caller)
	i.Records = append(i.Records, r.ID)
	return r.ID, nil
}

// Attest stores issuer's claim about subject at height and returns its id.
// An issuer cannot hold two active attestations with the same claim on the
// same subject (revoke first, then attest again).
func (b *Book) Attest(issuer address, subject, claim string, height int64) (int, error) {
	if !issuer.IsValid() {
		return 0, ErrBadCaller
	}
	kind, err := ParseSubject(subject)
	if err != nil {
		return 0, err
	}
	c, err := ValidateClaim(claim)
	if err != nil {
		return 0, err
	}
	s := b.subject(subject)
	for _, id := range s.Attests {
		a := b.MustAttestation(id)
		if a.Issuer == issuer && a.Claim == c && !a.Revoked {
			return 0, ErrDuplicateClaim
		}
	}
	b.lastAtt++
	a := &Attestation{ID: b.lastAtt, Issuer: issuer, Subject: subject, Kind: kind, Claim: c, Height: height}
	b.attests.Set(key(a.ID), a)
	s.Attests = append(s.Attests, a.ID)
	i := b.issuer(issuer)
	i.Attests = append(i.Attests, a.ID)
	return a.ID, nil
}

// Revoke marks attestation id as revoked at height. Only its issuer may do it,
// and only once.
func (b *Book) Revoke(caller address, id int, height int64) error {
	a, ok := b.Attestation(id)
	if !ok {
		return ErrUnknownID
	}
	if a.Issuer != caller {
		return ErrNotIssuer
	}
	if a.Revoked {
		return ErrAlreadyRevoked
	}
	a.Revoked = true
	a.RevokedHeight = height
	b.revoked++
	return nil
}

// Rec returns record id.
func (b *Book) Rec(id int) (*Record, bool) {
	v := b.records.Get(key(id))
	if v == nil {
		return nil, false
	}
	return v.(*Record), true
}

// Attestation returns attestation id.
func (b *Book) Attestation(id int) (*Attestation, bool) {
	v := b.attests.Get(key(id))
	if v == nil {
		return nil, false
	}
	return v.(*Attestation), true
}

// MustAttestation is Attestation that panics on a missing id (internal indexes only).
func (b *Book) MustAttestation(id int) *Attestation {
	a, ok := b.Attestation(id)
	if !ok {
		panic("sealbook: index points at missing attestation")
	}
	return a
}

func (b *Book) recs(ids []int) []*Record {
	out := make([]*Record, 0, len(ids))
	for _, id := range ids {
		if r, ok := b.Rec(id); ok {
			out = append(out, r)
		}
	}
	return out
}

func (b *Book) atts(ids []int) []*Attestation {
	out := make([]*Attestation, 0, len(ids))
	for _, id := range ids {
		out = append(out, b.MustAttestation(id))
	}
	return out
}

// RecordsOf returns every record of hash, oldest first.
func (b *Book) RecordsOf(hash string) []*Record {
	if v := b.bySubject.Get(hash); v != nil {
		return b.recs(v.(*index).Records)
	}
	return nil
}

// AttestationsAbout returns every attestation whose subject is s, oldest first.
func (b *Book) AttestationsAbout(s string) []*Attestation {
	if v := b.bySubject.Get(s); v != nil {
		return b.atts(v.(*index).Attests)
	}
	return nil
}

// AttestationsBy returns every attestation issued by a, oldest first.
func (b *Book) AttestationsBy(a address) []*Attestation {
	if v := b.byIssuer.Get(string(a)); v != nil {
		return b.atts(v.(*index).Attests)
	}
	return nil
}

// RecordsBy returns every record made by a, oldest first.
func (b *Book) RecordsBy(a address) []*Record {
	if v := b.byIssuer.Get(string(a)); v != nil {
		return b.recs(v.(*index).Records)
	}
	return nil
}

// LatestRecords returns up to n records, newest first.
func (b *Book) LatestRecords(n int) []*Record {
	var out []*Record
	for id := b.lastRec; id >= 1 && len(out) < n; id-- {
		if r, ok := b.Rec(id); ok {
			out = append(out, r)
		}
	}
	return out
}

// LatestAttestations returns up to n attestations, newest first.
func (b *Book) LatestAttestations(n int) []*Attestation {
	var out []*Attestation
	for id := b.lastAtt; id >= 1 && len(out) < n; id-- {
		if a, ok := b.Attestation(id); ok {
			out = append(out, a)
		}
	}
	return out
}

// Counts returns the number of records, attestations and revoked attestations.
func (b *Book) Counts() (records, attestations, revoked int) {
	return b.lastRec, b.lastAtt, b.revoked
}
