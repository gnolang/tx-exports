// Package escrow pays out when an email proves that something happened.
//
// A funder locks GNOT for a payee and describes an email that only the event
// can produce: the signing domain, the sender, words in the Subject and the
// Message-ID, and a phrase in the body. GitHub's "Merged #7 into main."
// notification is the model case: escrow a bounty, and it pays the
// contributor the moment anyone submits the merge notification.
//
// Anyone may submit the email; the money can only go to the payee. The
// DKIM signature is checked against Cachet's on-chain key registry, and unlike
// drops and badges the body is verified too (the bh= body hash), so the
// phrase really is part of what the domain signed. If no matching email
// arrives before the deadline, the funder takes the GNOT back.
//
// The body is submitted already canonicalized (RFC 6376 §3.4, the way the
// signature's c= says), together with the offset of the phrase in it. The
// realm then only hashes it (natively) and compares the phrase's bytes: if the
// hash equals bh=, the bytes are exactly what the domain signed, so nothing is
// lost, and a GitHub-sized body costs a few million gas instead of hundreds.
//
// The submitted email (headers and body) becomes public in the release
// transaction. That suits notifications about public events.
package escrow

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/dkim"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet"
)

const (
	MinAmount       int64 = 10_000 // 0.01 GNOT
	MaxDeadlineDays       = 365
	MaxField              = 200 // bytes per condition string
	MaxSubjectParts       = 5
	MaxTitle              = 140
	// ClockSkew tolerates a sender's clock running behind the chain's.
	ClockSkew int64 = 600

	StatusOpen     = "open"
	StatusReleased = "released"
	StatusRefunded = "refunded"

	denom = "ugnot"
	day   = int64(24 * 3600)
)

// Condition describes the email that releases an escrow. Every non-empty
// field must match, and each one is read from signed data only.
type Condition struct {
	Domain    string   // the signature's d=, exactly (lowercase)
	From      string   // the signed From address, exactly; "" accepts any sender the domain signs for
	Subject   []string // each must appear in the signed Subject
	MessageID string   // must appear in the signed Message-ID
	Body      string   // must appear verbatim in the canonicalized signed body
}

// Proof records the email that released an escrow.
type Proof struct {
	Key       string // registry key used, "domain/selector"
	From      string
	Subject   string
	SignedAt  int64 // the signature's t=
	Submitter address
}

type Escrow struct {
	ID        uint64
	Funder    address
	Payee     address
	Amount    int64
	Title     string
	Cond      Condition
	CreatedAt int64
	Deadline  int64
	Status    string
	SettledAt int64
	Proof     *Proof
}

type Stats struct {
	Escrows  int
	Locked   int64
	Released int
	Paid     int64
	Refunded int
}

var (
	escrows  avl.Tree // key(id) -> *Escrow
	byFunder avl.Tree // funder + "/" + key(id) -> true
	byPayee  avl.Tree // payee + "/" + key(id) -> true
	nextID   uint64   = 1
	stats    Stats
)

// CreateEscrow locks the ugnot sent with the call for payee until an email
// matching the condition is submitted. subject holds the required Subject
// words, one per line. deadlineDays (1 to 365) is when the funder may take
// the GNOT back if nothing matched. Returns the escrow ID.
func CreateEscrow(cur realm, payee address, title, domain, from, subject, messageID, body string, deadlineDays int) uint64 {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	amount := received(cur)
	if amount < MinAmount {
		panic("lock at least " + strconv.FormatInt(MinAmount, 10) + "ugnot")
	}
	if !payee.IsValid() {
		panic("invalid payee address")
	}
	if deadlineDays < 1 || deadlineDays > MaxDeadlineDays {
		panic("deadlineDays must be between 1 and 365")
	}
	c := Condition{
		Domain:    strings.ToLower(strings.TrimSpace(domain)),
		From:      strings.ToLower(strings.TrimSpace(from)),
		MessageID: strings.TrimSpace(messageID),
		Body:      strings.TrimSpace(body),
	}
	for _, s := range strings.Split(subject, "\n") {
		if s = strings.TrimSpace(s); s != "" {
			c.Subject = append(c.Subject, s)
		}
	}
	checkCondition(c)
	title = strings.TrimSpace(title)
	checkText("title", title, MaxTitle)

	funder := cur.Previous().Address()
	t := now()
	e := &Escrow{
		ID: nextID, Funder: funder, Payee: payee, Amount: amount, Title: title, Cond: c,
		CreatedAt: t, Deadline: t + int64(deadlineDays)*day, Status: StatusOpen,
	}
	nextID++
	escrows.Set(key(e.ID), e)
	byFunder.Set(funder.String()+"/"+key(e.ID), true)
	byPayee.Set(payee.String()+"/"+key(e.ID), true)
	stats.Escrows++
	stats.Locked += amount
	chain.Emit("EscrowCreated", "id", u64(e.ID), "funder", funder.String(), "payee", payee.String(), "amount", i64(amount), "domain", c.Domain)
	return e.ID
}

// Release pays escrow id to its payee. headers are the DKIM-signed headers
// of the email; body is its body in the signature's canonical form, and at is
// where the escrow's body phrase starts in it (ignored when there is none).
// Anyone may call it.
func Release(cur realm, id uint64, headers, body string, at int) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	e := mustEscrow(id)
	if e.Status != StatusOpen {
		panic("this escrow is already " + e.Status)
	}
	p, err := match(e, headers, body, at)
	if err != "" {
		panic(err)
	}
	p.Submitter = cur.Previous().Address()
	e.Status = StatusReleased
	e.SettledAt = now()
	e.Proof = p
	stats.Locked -= e.Amount
	stats.Released++
	stats.Paid += e.Amount
	pay(cur, e.Payee, e.Amount)
	chain.Emit("EscrowReleased", "id", u64(id), "payee", e.Payee.String(), "amount", i64(e.Amount), "key", p.Key)
}

// Refund returns an unreleased escrow to its funder after the deadline.
func Refund(cur realm, id uint64) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	e := mustEscrow(id)
	if cur.Previous().Address() != e.Funder {
		panic("only the funder can take an escrow back")
	}
	if e.Status != StatusOpen {
		panic("this escrow is already " + e.Status)
	}
	if now() < e.Deadline {
		panic("the deadline has not passed")
	}
	e.Status = StatusRefunded
	e.SettledAt = now()
	stats.Locked -= e.Amount
	stats.Refunded++
	pay(cur, e.Funder, e.Amount)
	chain.Emit("EscrowRefunded", "id", u64(id), "amount", i64(e.Amount))
}

// Check reports whether an email would release escrow id: "" if it would,
// otherwise the reason it would not. Read-only, for previews. The arguments
// are those of Release.
func Check(id uint64, headers, body string, at int) string {
	e := getEscrow(id)
	if e == nil {
		return "no such escrow"
	}
	if e.Status != StatusOpen {
		return "this escrow is already " + e.Status
	}
	_, err := match(e, headers, body, at)
	return err
}

// match verifies the email and checks it against the escrow's condition.
func match(e *Escrow, headers, body string, at int) (*Proof, string) {
	from, keyID, errMsg := cachet.VerifyHeaders(headers)
	if errMsg != "" {
		return nil, "email rejected: " + errMsg
	}
	// Money moves on this proof, so only keys taken from DNS count: a witnessed
	// key could be proposed by anyone and slip through unwatched.
	if tier := cachet.KeyTier(keyID); tier != "seeded" && tier != "dnssec" {
		return nil, "the signing key " + keyID + " is " + tier + ", not seeded from DNS"
	}
	hs, err := dkim.ParseHeaders(headers)
	if err != nil {
		return nil, "email rejected: " + err.Error()
	}
	// With one copy of each header, the value read here is the signed one.
	var sigH, subjH, idH dkim.Header
	nSig, nSubj, nID := 0, 0, 0
	for _, h := range hs {
		switch strings.ToLower(h.Name) {
		case "dkim-signature":
			sigH, nSig = h, nSig+1
		case "subject":
			subjH, nSubj = h, nSubj+1
		case "message-id":
			idH, nID = h, nID+1
		}
	}
	if nSig != 1 {
		return nil, "submit the headers with exactly one DKIM-Signature"
	}
	sig, err := dkim.ParseSignature(sigH)
	if err != nil {
		return nil, "email rejected: " + err.Error()
	}
	if strings.ToLower(sig.Domain+"/"+sig.Selector) != keyID { // registry key IDs are lowercase
		return nil, "signature mismatch"
	}
	if sig.BodyLength >= 0 {
		return nil, "signatures with l= are refused: they let text be appended to the signed body"
	}
	if !bodyHashMatches(body, sig) {
		return nil, "the body does not match the signature's body hash (bh=); submit it canonicalized as c=" + sig.BodyCanon
	}

	c := e.Cond
	if sig.Domain != c.Domain {
		return nil, "signed by " + sig.Domain + ", not " + c.Domain
	}
	if c.From != "" && strings.ToLower(from) != c.From {
		return nil, "sent from " + from + ", not " + c.From
	}
	subject := ""
	if len(c.Subject) > 0 {
		if nSubj != 1 || !signs(sig, "subject") {
			return nil, "the email needs exactly one Subject, covered by the signature"
		}
		subject = dkim.RelaxedValue(subjH.Value()) // unfolded: a long Subject wraps across lines
		for _, s := range c.Subject {
			if !strings.Contains(subject, s) {
				return nil, "the Subject does not contain " + strconv.Quote(s)
			}
		}
	}
	if c.MessageID != "" {
		if nID != 1 || !signs(sig, "message-id") {
			return nil, "the email needs exactly one Message-ID, covered by the signature"
		}
		if !strings.Contains(idH.Value(), c.MessageID) {
			return nil, "the Message-ID does not contain " + strconv.Quote(c.MessageID)
		}
	}
	if c.Body != "" && (at < 0 || at > len(body)-len(c.Body) || body[at:at+len(c.Body)] != c.Body) {
		return nil, "the body does not contain " + strconv.Quote(c.Body) + " at the given offset"
	}
	if sig.Timestamp == 0 {
		return nil, "the signature has no timestamp"
	}
	if sig.Timestamp < e.CreatedAt-ClockSkew {
		return nil, "this email was signed before the escrow was created"
	}
	if sig.Timestamp > e.Deadline {
		return nil, "this email was signed after the escrow's deadline"
	}
	if sig.Timestamp > now()+day {
		return nil, "this email's timestamp is in the future"
	}
	return &Proof{Key: keyID, From: from, Subject: subject, SignedAt: sig.Timestamp}, ""
}

func bodyHashMatches(body string, sig *dkim.Signature) bool {
	if sig.Algorithm != "rsa-sha256" && sig.Algorithm != "ed25519-sha256" {
		return false
	}
	h := sha256.Sum256([]byte(body))
	if len(sig.BodyHash) != len(h) {
		return false
	}
	for i := range h {
		if h[i] != sig.BodyHash[i] {
			return false
		}
	}
	return true
}

func signs(sig *dkim.Signature, name string) bool {
	for _, n := range sig.SignedHeaders {
		if n == name {
			return true
		}
	}
	return false
}

func checkCondition(c Condition) {
	if c.Domain == "" || !strings.Contains(c.Domain, ".") || len(c.Domain) > 253 || strings.ContainsAny(c.Domain, " @/") {
		panic("domain must be a mail domain such as github.com")
	}
	if c.From != "" && (!strings.HasSuffix(c.From, "@"+c.Domain) && !strings.HasSuffix(c.From, "."+c.Domain)) {
		panic("from must be an address at the domain or one of its subdomains")
	}
	if len(c.Subject) == 0 && c.MessageID == "" && c.Body == "" {
		panic("describe the email: give a Subject, Message-ID or body condition")
	}
	if len(c.Subject) > MaxSubjectParts {
		panic("at most 5 Subject conditions")
	}
	checkText("domain", c.Domain, MaxField)
	checkText("from", c.From, MaxField)
	for _, s := range c.Subject {
		checkText("subject", s, MaxField)
	}
	checkText("messageID", c.MessageID, MaxField)
	checkText("body", c.Body, MaxField)
}

func checkText(field, s string, max int) {
	if len(s) > max {
		panic(field + " is too long (max " + strconv.Itoa(max) + " bytes)")
	}
	for _, r := range s {
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r < 0xa0) {
			panic(field + " must not contain control characters")
		}
		if r == 0xfffd || (r >= 0xe0000 && r <= 0xe007f) {
			panic(field + " must be valid UTF-8 text without invisible tag characters")
		}
	}
}

// ---------------------------------------------------------------- helpers

func received(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user (maketx call)")
	}
	var amt int64
	for _, c := range unsafe.OriginSend() {
		if c.Denom != denom {
			panic("only " + denom + " is accepted")
		}
		amt += c.Amount
	}
	return amt
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func mustEscrow(id uint64) *Escrow {
	e := getEscrow(id)
	if e == nil {
		panic("no such escrow")
	}
	return e
}

func getEscrow(id uint64) *Escrow {
	x := escrows.Get(key(id))
	if x == nil {
		return nil
	}
	return x.(*Escrow)
}

func key(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 12-len(s)) + s
}

func now() int64          { return time.Now().Unix() }
func u64(x uint64) string { return strconv.FormatUint(x, 10) }
func i64(x int64) string  { return strconv.FormatInt(x, 10) }
