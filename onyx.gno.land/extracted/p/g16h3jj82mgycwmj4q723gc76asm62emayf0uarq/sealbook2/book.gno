// Package sealbook2 is the pure logic behind the Sealbook notary realm.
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
//
// Cost model: every write and lookup is O(log n) in avl trees. Per-subject and
// per-issuer lists are avl trees too, so counts are O(1) and a page of results
// is O(log n + page size), however long a list grows. Nothing ever scans a
// whole list.
package sealbook2

import (
	"strconv"

	"gno.land/p/nt/avl/v0"
)

// MaxPage is the largest page size the list functions return.
const MaxPage = 50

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

// list is an append-only, id-ordered list stored as an avl tree
// (padded id -> entry), so it can be counted and paged cheaply.
type list struct {
	t *avl.Tree
}

func newList() *list { return &list{t: avl.NewTree()} }

func (l *list) add(id int, v any) { l.t.Set(key(id), v) }

func (l *list) size() int {
	if l == nil {
		return 0
	}
	return l.t.Size()
}

// page returns up to limit entries starting at offset, oldest first.
func (l *list) page(offset, limit int) []any {
	if l == nil || offset < 0 || limit <= 0 {
		return nil
	}
	if limit > MaxPage {
		limit = MaxPage
	}
	var out []any
	l.t.IterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, v)
		return false
	})
	return out
}

// index holds the lists attached to one subject (hash or address) or issuer.
type index struct {
	Records *list
	Attests *list
}

func newIndex() *index { return &index{Records: newList(), Attests: newList()} }

// Book is the notary's state. The zero value is not usable; call NewBook.
type Book struct {
	records   *avl.Tree // padded id -> *Record
	attests   *avl.Tree // padded id -> *Attestation
	seen      *avl.Tree // hash + "/" + caller -> record id
	active    *avl.Tree // issuer + "|" + subject + "|" + claim -> attestation id (active only)
	bySubject *avl.Tree // hash or address -> *index
	byIssuer  *avl.Tree // address -> *index
	lastRec   int
	lastAtt   int
	revoked   int
}

// NewBook returns an empty Book.
func NewBook() *Book {
	return &Book{
		records:   avl.NewTree(),
		attests:   avl.NewTree(),
		seen:      avl.NewTree(),
		active:    avl.NewTree(),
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

// claimKey is unambiguous: issuer and subject are fixed-format (bech32 or
// hex) and never contain '|'.
func claimKey(issuer address, subject, claim string) string {
	return string(issuer) + "|" + subject + "|" + claim
}

func getIndex(t *avl.Tree, k string) *index {
	if v := t.Get(k); v != nil {
		return v.(*index)
	}
	return nil
}

func mustIndex(t *avl.Tree, k string) *index {
	if idx := getIndex(t, k); idx != nil {
		return idx
	}
	idx := newIndex()
	t.Set(k, idx)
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
	mustIndex(b.bySubject, hash).Records.add(r.ID, r)
	mustIndex(b.byIssuer, string(caller)).Records.add(r.ID, r)
	return r.ID, nil
}

// Attest stores issuer's claim about subject at height and returns its id.
// An issuer cannot hold two active attestations with the same claim on the
// same subject (revoke first, then attest again). The check is one tree
// lookup, not a scan.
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
	ck := claimKey(issuer, subject, c)
	if b.active.Has(ck) {
		return 0, ErrDuplicateClaim
	}
	b.lastAtt++
	a := &Attestation{ID: b.lastAtt, Issuer: issuer, Subject: subject, Kind: kind, Claim: c, Height: height}
	b.attests.Set(key(a.ID), a)
	b.active.Set(ck, a.ID)
	mustIndex(b.bySubject, subject).Attests.add(a.ID, a)
	mustIndex(b.byIssuer, string(issuer)).Attests.add(a.ID, a)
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
	b.active.Remove(claimKey(a.Issuer, a.Subject, a.Claim))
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

func recs(vs []any) []*Record {
	out := make([]*Record, len(vs))
	for i, v := range vs {
		out[i] = v.(*Record)
	}
	return out
}

func atts(vs []any) []*Attestation {
	out := make([]*Attestation, len(vs))
	for i, v := range vs {
		out[i] = v.(*Attestation)
	}
	return out
}

func (b *Book) subjectRecs(k string) *list {
	if idx := getIndex(b.bySubject, k); idx != nil {
		return idx.Records
	}
	return nil
}

func (b *Book) subjectAtts(k string) *list {
	if idx := getIndex(b.bySubject, k); idx != nil {
		return idx.Attests
	}
	return nil
}

func (b *Book) issuerRecs(a address) *list {
	if idx := getIndex(b.byIssuer, string(a)); idx != nil {
		return idx.Records
	}
	return nil
}

func (b *Book) issuerAtts(a address) *list {
	if idx := getIndex(b.byIssuer, string(a)); idx != nil {
		return idx.Attests
	}
	return nil
}

// RecordsOf returns up to limit records of hash from offset, oldest first.
func (b *Book) RecordsOf(hash string, offset, limit int) []*Record {
	return recs(b.subjectRecs(hash).page(offset, limit))
}

// CountRecordsOf returns how many addresses recorded hash, in O(1).
func (b *Book) CountRecordsOf(hash string) int { return b.subjectRecs(hash).size() }

// AttestationsAbout returns up to limit attestations about s from offset, oldest first.
func (b *Book) AttestationsAbout(s string, offset, limit int) []*Attestation {
	return atts(b.subjectAtts(s).page(offset, limit))
}

// CountAttestationsAbout returns how many attestations name s as subject.
func (b *Book) CountAttestationsAbout(s string) int { return b.subjectAtts(s).size() }

// AttestationsBy returns up to limit attestations issued by a from offset, oldest first.
func (b *Book) AttestationsBy(a address, offset, limit int) []*Attestation {
	return atts(b.issuerAtts(a).page(offset, limit))
}

// CountAttestationsBy returns how many attestations a issued.
func (b *Book) CountAttestationsBy(a address) int { return b.issuerAtts(a).size() }

// RecordsBy returns up to limit records made by a from offset, oldest first.
func (b *Book) RecordsBy(a address, offset, limit int) []*Record {
	return recs(b.issuerRecs(a).page(offset, limit))
}

// CountRecordsBy returns how many records a made.
func (b *Book) CountRecordsBy(a address) int { return b.issuerRecs(a).size() }

// LatestRecords returns up to n (max MaxPage) records, newest first.
func (b *Book) LatestRecords(n int) []*Record {
	if n > MaxPage {
		n = MaxPage
	}
	var out []*Record
	for id := b.lastRec; id >= 1 && len(out) < n; id-- {
		if r, ok := b.Rec(id); ok {
			out = append(out, r)
		}
	}
	return out
}

// LatestAttestations returns up to n (max MaxPage) attestations, newest first.
func (b *Book) LatestAttestations(n int) []*Attestation {
	if n > MaxPage {
		n = MaxPage
	}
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
