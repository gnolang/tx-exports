// Package cosign models a document that several parties sign on chain.
//
// A Document pins the SHA-256 digest of a file, names the addresses that
// must sign it and tracks each answer. A signer confirms by submitting the
// digest of their own copy, so nobody signs a file they have not hashed.
//
// The package holds no state of its own: a realm creates Documents, keeps
// them, and calls the methods below with the block time and height.
package cosign

import (
	"errors"
	"strings"
	"time"
)

const (
	MaxSigners   = 12
	MaxTitleLen  = 80
	MaxNoteLen   = 280
	MaxReasonLen = 140
	DigestLen    = 64
)

var (
	ErrBadDigest       = errors.New("digest must be 64 hex characters (SHA-256)")
	ErrDigestMismatch  = errors.New("digest does not match the registered document")
	ErrNoSigners       = errors.New("at least one signer is required")
	ErrTooManySigners  = errors.New("too many signers")
	ErrBadAddress      = errors.New("invalid signer address")
	ErrEmptyTitle      = errors.New("title is required")
	ErrTitleTooLong    = errors.New("title is too long")
	ErrNoteTooLong     = errors.New("note is too long")
	ErrReasonTooLong   = errors.New("reason is too long")
	ErrNotSigner       = errors.New("caller is not a signer of this document")
	ErrAlreadyAnswered = errors.New("signer has already answered")
	ErrNotOpen         = errors.New("document is no longer collecting signatures")
	ErrNotOwner        = errors.New("only the document owner can do this")
	ErrAlreadyRevoked  = errors.New("document is already revoked")
	ErrSameOwner       = errors.New("new owner is the current owner")
	ErrBadOwner        = errors.New("invalid new owner address")
)

// Status is the lifecycle state of a Document at a given time.
type Status int

const (
	Collecting Status = iota // waiting for signatures
	Complete                 // every signer signed
	Declined                 // at least one signer declined
	Expired                  // the signing deadline passed first
	Revoked                  // the owner withdrew the document
)

func (s Status) String() string {
	switch s {
	case Collecting:
		return "Collecting signatures"
	case Complete:
		return "Fully signed"
	case Declined:
		return "Declined"
	case Expired:
		return "Expired"
	case Revoked:
		return "Revoked"
	}
	return "Unknown"
}

// Badge is a short label with an emoji, for rendering.
func (s Status) Badge() string {
	switch s {
	case Collecting:
		return "🟡 Collecting"
	case Complete:
		return "🟢 Fully signed"
	case Declined:
		return "🔴 Declined"
	case Expired:
		return "⚪ Expired"
	case Revoked:
		return "⛔ Revoked"
	}
	return "Unknown"
}

// Answer is one signer's slot on a Document.
type Answer struct {
	Signer   address
	Signed   bool
	Declined bool
	Reason   string
	At       time.Time
	Height   int64
}

// Answered reports whether the signer has signed or declined.
func (a *Answer) Answered() bool { return a.Signed || a.Declined }

// Entry is one line of a Document's audit trail.
type Entry struct {
	At     time.Time
	Height int64
	Actor  address
	Action string
	Detail string
}

// Document is a file fingerprint plus the parties that must sign it.
type Document struct {
	ID        int
	Digest    string
	Title     string
	Note      string
	Creator   address
	Owner     address
	CreatedAt time.Time
	Height    int64
	Deadline  time.Time // zero means no deadline
	Answers   []*Answer
	Revoked   bool
	Reason    string
	Trail     []Entry
}

// NormalizeDigest accepts "abcd..." or "sha256:ABCD..." and returns the
// lowercase 64-character hex form.
func NormalizeDigest(s string) (string, error) {
	s = strings.TrimSpace(strings.ToLower(s))
	s = strings.TrimPrefix(s, "sha256:")
	if len(s) != DigestLen {
		return "", ErrBadDigest
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return "", ErrBadDigest
		}
	}
	return s, nil
}

// ParseSigners splits a list of addresses separated by commas, spaces or
// newlines, checks each one and drops duplicates (keeping order).
func ParseSigners(s string) ([]address, error) {
	fields := strings.FieldsFunc(s, func(r rune) bool {
		return r == ',' || r == ' ' || r == '\n' || r == '\t' || r == ';'
	})
	seen := map[string]bool{}
	out := []address{}
	for _, f := range fields {
		a := address(f)
		if !a.IsValid() {
			return nil, ErrBadAddress
		}
		if seen[f] {
			continue
		}
		seen[f] = true
		out = append(out, a)
	}
	if len(out) == 0 {
		return nil, ErrNoSigners
	}
	if len(out) > MaxSigners {
		return nil, ErrTooManySigners
	}
	return out, nil
}

func cleanText(s string) string {
	return strings.TrimSpace(s)
}

// New builds a Document after validating every input.
func New(id int, digest, title, note string, creator address, signers []address, now time.Time, height int64, deadline time.Time) (*Document, error) {
	d, err := NormalizeDigest(digest)
	if err != nil {
		return nil, err
	}
	title = cleanText(title)
	note = cleanText(note)
	if title == "" {
		return nil, ErrEmptyTitle
	}
	if len(title) > MaxTitleLen {
		return nil, ErrTitleTooLong
	}
	if len(note) > MaxNoteLen {
		return nil, ErrNoteTooLong
	}
	if len(signers) == 0 {
		return nil, ErrNoSigners
	}
	if len(signers) > MaxSigners {
		return nil, ErrTooManySigners
	}
	answers := make([]*Answer, 0, len(signers))
	for _, s := range signers {
		if !s.IsValid() {
			return nil, ErrBadAddress
		}
		answers = append(answers, &Answer{Signer: s})
	}
	doc := &Document{
		ID:        id,
		Digest:    d,
		Title:     title,
		Note:      note,
		Creator:   creator,
		Owner:     creator,
		CreatedAt: now,
		Height:    height,
		Deadline:  deadline,
		Answers:   answers,
	}
	doc.log(now, height, creator, "registered", "")
	return doc, nil
}

func (d *Document) log(now time.Time, height int64, actor address, action, detail string) {
	d.Trail = append(d.Trail, Entry{At: now, Height: height, Actor: actor, Action: action, Detail: detail})
}

// StatusAt returns the Document's state at time now.
func (d *Document) StatusAt(now time.Time) Status {
	if d.Revoked {
		return Revoked
	}
	signed := 0
	for _, a := range d.Answers {
		if a.Declined {
			return Declined
		}
		if a.Signed {
			signed++
		}
	}
	if signed == len(d.Answers) {
		return Complete
	}
	if !d.Deadline.IsZero() && now.After(d.Deadline) {
		return Expired
	}
	return Collecting
}

// AnswerOf returns the signer slot for addr, or nil.
func (d *Document) AnswerOf(addr address) *Answer {
	for _, a := range d.Answers {
		if a.Signer == addr {
			return a
		}
	}
	return nil
}

// IsSigner reports whether addr is one of the required signers.
func (d *Document) IsSigner(addr address) bool { return d.AnswerOf(addr) != nil }

// SignedCount returns how many signers have signed.
func (d *Document) SignedCount() int {
	n := 0
	for _, a := range d.Answers {
		if a.Signed {
			n++
		}
	}
	return n
}

// Pending returns the signers who have not answered yet.
func (d *Document) Pending() []address {
	out := []address{}
	for _, a := range d.Answers {
		if !a.Answered() {
			out = append(out, a.Signer)
		}
	}
	return out
}

// CompletedAt returns the time of the last signature of a fully signed
// Document, or the zero time.
func (d *Document) CompletedAt() time.Time {
	var last time.Time
	for _, a := range d.Answers {
		if !a.Signed {
			return time.Time{}
		}
		if a.At.After(last) {
			last = a.At
		}
	}
	return last
}

// Sign records signer's signature. digest must be the SHA-256 of the
// signer's own copy and match the registered one.
func (d *Document) Sign(signer address, digest string, now time.Time, height int64) error {
	if d.StatusAt(now) != Collecting {
		return ErrNotOpen
	}
	a := d.AnswerOf(signer)
	if a == nil {
		return ErrNotSigner
	}
	if a.Answered() {
		return ErrAlreadyAnswered
	}
	got, err := NormalizeDigest(digest)
	if err != nil {
		return err
	}
	if got != d.Digest {
		return ErrDigestMismatch
	}
	a.Signed = true
	a.At = now
	a.Height = height
	d.log(now, height, signer, "signed", "")
	if d.StatusAt(now) == Complete {
		d.log(now, height, signer, "completed", "all signatures collected")
	}
	return nil
}

// Decline records that signer refuses to sign, with an optional reason.
func (d *Document) Decline(signer address, reason string, now time.Time, height int64) error {
	if d.StatusAt(now) != Collecting {
		return ErrNotOpen
	}
	a := d.AnswerOf(signer)
	if a == nil {
		return ErrNotSigner
	}
	if a.Answered() {
		return ErrAlreadyAnswered
	}
	reason = cleanText(reason)
	if len(reason) > MaxReasonLen {
		return ErrReasonTooLong
	}
	a.Declined = true
	a.Reason = reason
	a.At = now
	a.Height = height
	d.log(now, height, signer, "declined", reason)
	return nil
}

// Revoke lets the owner withdraw the Document at any stage. The record and
// its signatures stay readable; the status becomes Revoked.
func (d *Document) Revoke(actor address, reason string, now time.Time, height int64) error {
	if actor != d.Owner {
		return ErrNotOwner
	}
	if d.Revoked {
		return ErrAlreadyRevoked
	}
	reason = cleanText(reason)
	if len(reason) > MaxReasonLen {
		return ErrReasonTooLong
	}
	d.Revoked = true
	d.Reason = reason
	d.log(now, height, actor, "revoked", reason)
	return nil
}

// Transfer hands ownership (the right to revoke and transfer) to newOwner.
func (d *Document) Transfer(actor, newOwner address, now time.Time, height int64) error {
	if actor != d.Owner {
		return ErrNotOwner
	}
	if !newOwner.IsValid() {
		return ErrBadOwner
	}
	if newOwner == d.Owner {
		return ErrSameOwner
	}
	d.Owner = newOwner
	d.log(now, height, actor, "transferred", newOwner.String())
	return nil
}

// Short returns a compact form of a digest, like "3f2a9c…b41e".
func Short(digest string) string {
	if len(digest) <= 12 {
		return digest
	}
	return digest[:6] + "…" + digest[len(digest)-4:]
}
