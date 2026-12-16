package cachet

import (
	"chain"
	"strconv"

	"gno.land/p/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/dkim"
)

// Drop statuses.
const (
	DropOpen     = "open"
	DropClaimed  = "claimed"
	DropRefunded = "refunded"
)

const (
	MinDropAmount int64 = 10_000 // 0.01 GNOT
	MaxDropDays         = 365
	MaxMemoLen          = 140
	dropTag             = "cachet-drop:v1:"
)

// Drop is GNOT escrowed for whoever can prove control of an email address.
// The realm never sees the address: only a salted hash of it.
type Drop struct {
	ID         uint64
	Sender     address
	Commitment string // hex sha256("cachet-drop:v1:" + email + ":" + salt)
	Amount     int64  // ugnot
	CreatedAt  int64
	ExpiresAt  int64
	Memo       string
	Status     string
	ClaimedBy  address
	ClaimedAt  int64
	Domain     string // email domain, revealed by the claim
}

func dropKey(id uint64) string {
	// Zero-padded so the tree iterates in id order.
	s := strconv.FormatUint(id, 10)
	for len(s) < 12 {
		s = "0" + s
	}
	return s
}

func getDrop(id uint64) *Drop {
	v := drops.Get(dropKey(id))
	if v == nil {
		return nil
	}
	return v.(*Drop)
}

func mustDrop(id uint64) *Drop {
	d := getDrop(id)
	if d == nil {
		panic("drop not found")
	}
	return d
}

// DropCommitment is the hash the web client computes before CreateDrop. It is
// exposed so anyone can check the client.
func DropCommitment(email, salt string) string {
	return sha256Hex(dropTag + normEmail(email) + ":" + salt)
}

// CreateDrop escrows the ugnot sent with the call for the owner of an email
// address. commitment is DropCommitment(email, salt), computed in the
// browser; the salt travels only in the claim link the sender shares. After
// expiresInDays the sender can take the funds back with RefundDrop.
func CreateDrop(cur realm, commitment string, expiresInDays int, memo string) uint64 {
	assertCurrent(cur)
	amount := received(cur)
	if amount < MinDropAmount {
		panic("send at least " + strconv.FormatInt(MinDropAmount, 10) + "ugnot")
	}
	if !isHex(commitment, 64) {
		panic("commitment must be 64 lowercase hex characters")
	}
	if expiresInDays < 1 || expiresInDays > MaxDropDays {
		panic("expiresInDays must be between 1 and 365")
	}
	if len(memo) > MaxMemoLen {
		panic("memo too long")
	}
	id := nextDropID
	nextDropID++
	t := now()
	d := &Drop{
		ID: id, Sender: cur.Previous().Address(), Commitment: commitment, Amount: amount,
		CreatedAt: t, ExpiresAt: t + int64(expiresInDays)*86400, Memo: memo, Status: DropOpen,
	}
	drops.Set(dropKey(id), d)
	stats.Drops++
	stats.UgnotSent += amount
	chain.Emit("DropCreated", "id", strconv.FormatUint(id, 10), "amount", strconv.FormatInt(amount, 10))
	record("drop", "drop #"+strconv.FormatUint(id, 10)+" created: "+gnot(amount))
	return id
}

// ClaimDrop pays a drop to the caller. headers is a DKIM-signed email from
// the recipient to themselves (header section only) whose signed Subject
// is exactly "cachet:<caller address>". salt is the one from the claim link.
//
// The From address becomes public in the transaction data.
func ClaimDrop(cur realm, id uint64, salt string, headers string) {
	assertCurrent(cur)
	caller := cur.Previous().Address()
	d := mustDrop(id)
	if d.Status != DropOpen {
		panic("drop is " + d.Status)
	}
	if now() > d.ExpiresAt {
		panic("drop expired")
	}
	if !isHex(salt, 32) {
		panic("salt must be 32 lowercase hex characters")
	}
	res, k := verifyBound(headers, caller)
	if DropCommitment(res.FromAddress(), salt) != d.Commitment {
		panic("this email address is not the drop's recipient")
	}
	d.Status, d.ClaimedBy, d.ClaimedAt, d.Domain = DropClaimed, caller, now(), res.FromDomain()
	k.Uses++
	stats.DropsClaimed++
	stats.UgnotClaimed += d.Amount
	pay(cur, caller, d.Amount)
	chain.Emit("DropClaimed", "id", strconv.FormatUint(id, 10), "by", caller.String(), "domain", d.Domain)
	record("claim", "drop #"+strconv.FormatUint(id, 10)+" claimed via @"+d.Domain)
}

// RefundDrop returns an expired, unclaimed drop to its sender.
func RefundDrop(cur realm, id uint64) {
	assertCurrent(cur)
	d := mustDrop(id)
	if cur.Previous().Address() != d.Sender {
		panic("only the sender can refund")
	}
	if d.Status != DropOpen {
		panic("drop is " + d.Status)
	}
	if now() <= d.ExpiresAt {
		panic("drop has not expired")
	}
	d.Status = DropRefunded
	stats.DropsRefunded++
	pay(cur, d.Sender, d.Amount)
	chain.Emit("DropRefunded", "id", strconv.FormatUint(id, 10))
	record("refund", "drop #"+strconv.FormatUint(id, 10)+" refunded")
}

// verifyBound verifies headers against the registry and checks that the
// signed Subject names addr. It returns the result and the key used.
func verifyBound(headers string, addr address) (*dkim.Result, *KeyEntry) {
	res, err := dkimVerify(headers)
	if err != nil {
		panic(err.Error())
	}
	subject, ok := res.Header("subject")
	if !ok {
		panic("the Subject must be covered by the DKIM signature")
	}
	if !subjectNames(subject, addr) {
		panic("the signed Subject must be exactly " + SubjectPrefix + addr.String())
	}
	stats.Verifications++
	return res, getKey(res.Sig.Domain, res.Sig.Selector)
}

func dkimVerify(headers string) (*dkim.Result, error) {
	return dkim.Verify(headers, lookupActive)
}

func gnot(ugnot int64) string {
	whole := ugnot / 1_000_000
	frac := ugnot % 1_000_000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	f := strconv.FormatInt(frac+1_000_000, 10)[1:]
	for len(f) > 0 && f[len(f)-1] == '0' {
		f = f[:len(f)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + f + " GNOT"
}
