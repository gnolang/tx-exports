// Package vault holds GNOT that can be recovered with an email.
//
// The owner deposits GNOT and registers a salted hash of an email address.
// If they lose their wallet, they send themselves an email whose Subject is
// "cachet:<new wallet>" from that address, and submit its signed headers
// from the new wallet together with the salt. The DKIM signature is checked
// against Cachet's on-chain key registry. A successful proof starts a
// countdown the owner chose (1 to 30 days). Until it ends, the current owner
// can cancel it, withdraw or change the email, so a hacked inbox alone cannot
// take the vault. When it ends, anyone can finish the handover.
//
// Only the hash of the email is stored. The address becomes public only if a
// recovery is started, because its signed headers are part of that
// transaction.
package vault

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/dkim"
	"gno.land/p/nt/avl/v0"
	"gno.land/r/g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m/cachet"
)

const (
	MinDeposit   int64 = 10_000 // 0.01 GNOT
	MinDelayDays       = 1
	MaxDelayDays       = 30
	// MaxProofAge is how old (by its DKIM t= timestamp) a recovery email may be.
	MaxProofAge int64 = 7 * 24 * 3600
	// CommitPrefix domain-separates vault commitments from Cachet drops.
	CommitPrefix = "cachet-vault:v1:"

	denom = "ugnot"
	day   = int64(24 * 3600)
)

// Recovery is a pending handover to a new owner.
type Recovery struct {
	NewOwner  address
	Domain    string // domain of the proving email, shown publicly
	StartedAt int64
	ReadyAt   int64
}

// Vault is one recoverable balance.
type Vault struct {
	ID         uint64
	Owner      address
	Commitment string // sha256(CommitPrefix + email + ":" + salt), hex
	Balance    int64
	Delay      int64 // seconds
	CreatedAt  int64
	Recovery   *Recovery
	Recovered  int // completed recoveries
}

// Stats are public counters.
type Stats struct {
	Vaults     int
	Held       int64
	Recoveries int // started
	Completed  int
	Cancelled  int
}

var (
	vaults  avl.Tree // vaultKey(id) -> *Vault
	byOwner avl.Tree // owner + "/" + vaultKey(id) -> true
	nextID  uint64   = 1
	stats   Stats
)

// ---------------------------------------------------------------- owner

// CreateVault opens a vault holding the ugnot sent with the call. commitment
// is VaultCommitment(email, salt), computed in the browser; delayDays is the
// recovery countdown (1 to 30). Returns the vault ID.
func CreateVault(cur realm, commitment string, delayDays int) uint64 {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	amount := received(cur)
	if amount < MinDeposit {
		panic("deposit at least " + strconv.FormatInt(MinDeposit, 10) + "ugnot")
	}
	checkCommitment(commitment)
	if delayDays < MinDelayDays || delayDays > MaxDelayDays {
		panic("delayDays must be between 1 and 30")
	}
	owner := cur.Previous().Address()
	v := &Vault{
		ID:         nextID,
		Owner:      owner,
		Commitment: commitment,
		Balance:    amount,
		Delay:      int64(delayDays) * day,
		CreatedAt:  now(),
	}
	nextID++
	vaults.Set(vaultKey(v.ID), v)
	byOwner.Set(ownerKey(owner, v.ID), true)
	stats.Vaults++
	stats.Held += amount
	chain.Emit("VaultCreated", "id", u64(v.ID), "owner", owner.String(), "amount", i64(amount))
	return v.ID
}

// Deposit adds the ugnot sent with the call to a vault. Anyone may deposit.
func Deposit(cur realm, id uint64) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	amount := received(cur)
	if amount <= 0 {
		panic("send some ugnot to deposit")
	}
	v := mustVault(id)
	v.Balance += amount
	stats.Held += amount
	chain.Emit("VaultDeposit", "id", u64(id), "amount", i64(amount))
}

// Withdraw sends amount ugnot (0 means everything) to the owner.
func Withdraw(cur realm, id uint64, amount int64) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustOwn(cur, id)
	if amount == 0 {
		amount = v.Balance
	}
	if amount < 0 || amount > v.Balance {
		panic("amount must be between 1 and the vault balance")
	}
	v.Balance -= amount
	stats.Held -= amount
	pay(cur, v.Owner, amount)
	chain.Emit("VaultWithdraw", "id", u64(id), "amount", i64(amount))
}

// SetEmail replaces the recovery email (a new commitment) and cancels any
// pending recovery.
func SetEmail(cur realm, id uint64, commitment string) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustOwn(cur, id)
	checkCommitment(commitment)
	v.Commitment = commitment
	if v.Recovery != nil {
		v.Recovery = nil
		stats.Cancelled++
	}
	chain.Emit("VaultEmailChanged", "id", u64(id))
}

// CancelRecovery stops a pending recovery. Only the current owner can call it.
func CancelRecovery(cur realm, id uint64) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustOwn(cur, id)
	if v.Recovery == nil {
		panic("no recovery is pending")
	}
	v.Recovery = nil
	stats.Cancelled++
	chain.Emit("RecoveryCancelled", "id", u64(id))
}

// ---------------------------------------------------------------- recovery

// StartRecovery begins handing vault id to the caller. headers are the
// DKIM-signed headers of an email sent from the vault's email address with
// the Subject "cachet:<caller address>"; salt is the one from the recovery
// kit. The vault moves after the owner's chosen delay unless they cancel.
func StartRecovery(cur realm, id uint64, salt string, headers string) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	caller := cur.Previous().Address()
	v := mustVault(id)
	if caller == v.Owner {
		panic("you already own this vault")
	}
	if !isHex(salt, 32) {
		panic("salt must be 32 hex characters")
	}
	from, domain := verifyProof(headers, caller)
	if VaultCommitment(from, salt) != v.Commitment {
		panic("this email or salt does not match the vault")
	}
	t := now()
	if v.Recovery == nil {
		stats.Recoveries++
	}
	v.Recovery = &Recovery{NewOwner: caller, Domain: domain, StartedAt: t, ReadyAt: t + v.Delay}
	chain.Emit("RecoveryStarted", "id", u64(id), "newOwner", caller.String(), "readyAt", i64(t+v.Delay))
}

// FinishRecovery completes a recovery whose countdown has ended. Anyone may
// call it; the vault goes to the address named in the recovery.
func FinishRecovery(cur realm, id uint64) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
	v := mustVault(id)
	r := v.Recovery
	if r == nil {
		panic("no recovery is pending")
	}
	if now() < r.ReadyAt {
		panic("the recovery countdown has not ended")
	}
	byOwner.Remove(ownerKey(v.Owner, id))
	old := v.Owner
	v.Owner = r.NewOwner
	v.Recovery = nil
	v.Recovered++
	byOwner.Set(ownerKey(v.Owner, id), true)
	stats.Completed++
	chain.Emit("RecoveryFinished", "id", u64(id), "from", old.String(), "to", v.Owner.String())
}

// verifyProof checks the email and returns its signed From address and the
// domain. The signature and From come from cachet.VerifyHeaders (the same
// verifier and key registry as drops and badges). To read the Subject safely
// the block must hold exactly one DKIM-Signature and exactly one Subject, and
// that signature must cover the Subject: then the Subject read here is the
// signed one.
func verifyProof(headers string, caller address) (from, domain string) {
	from, key, errMsg := cachet.VerifyHeaders(headers)
	if errMsg != "" {
		panic("email rejected: " + errMsg)
	}
	hs, err := dkim.ParseHeaders(headers)
	if err != nil {
		panic("email rejected: " + err.Error())
	}
	var sigH, subjH dkim.Header
	nSig, nSubj := 0, 0
	for _, h := range hs {
		switch strings.ToLower(h.Name) {
		case "dkim-signature":
			sigH = h
			nSig++
		case "subject":
			subjH = h
			nSubj++
		}
	}
	if nSig != 1 {
		panic("submit the headers with exactly one DKIM-Signature")
	}
	if nSubj != 1 {
		panic("the email must have exactly one Subject")
	}
	sig, err := dkim.ParseSignature(sigH)
	if err != nil {
		panic("email rejected: " + err.Error())
	}
	if strings.ToLower(sig.Domain+"/"+sig.Selector) != key { // registry key IDs are lowercase
		panic("signature mismatch")
	}
	signed := false
	for _, n := range sig.SignedHeaders {
		if n == "subject" {
			signed = true
			break
		}
	}
	if !signed {
		panic("the Subject is not covered by the signature")
	}
	// Exactly "cachet:<caller>": a reply or auto-reply from the vault's mailbox
	// to a message someone else wrote must not hand them the vault.
	if strings.ToLower(dkim.RelaxedValue(subjH.Value())) != cachet.SubjectPrefix+caller.String() {
		panic("the signed Subject must be exactly " + cachet.SubjectPrefix + caller.String())
	}
	if sig.Timestamp == 0 {
		panic("the signature has no timestamp")
	}
	t := now()
	if sig.Timestamp < t-MaxProofAge {
		panic("this email is more than 7 days old; send a fresh one")
	}
	if sig.Timestamp > t+day {
		panic("this email's timestamp is in the future")
	}
	at := strings.LastIndex(from, "@")
	return from, from[at+1:]
}

// ---------------------------------------------------------------- helpers

// VaultCommitment is what CreateVault and SetEmail expect:
// hex(sha256(CommitPrefix + lowercase(trimmed email) + ":" + salt)).
func VaultCommitment(email, salt string) string {
	h := sha256.Sum256([]byte(CommitPrefix + strings.ToLower(strings.TrimSpace(email)) + ":" + salt))
	return hex.EncodeToString(h[:])
}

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

func mustVault(id uint64) *Vault {
	v := getVault(id)
	if v == nil {
		panic("no such vault")
	}
	return v
}

func mustOwn(cur realm, id uint64) *Vault {
	v := mustVault(id)
	if cur.Previous().Address() != v.Owner {
		panic("only the vault owner can do this")
	}
	return v
}

func getVault(id uint64) *Vault {
	x := vaults.Get(vaultKey(id))
	if x == nil {
		return nil
	}
	return x.(*Vault)
}

func checkCommitment(c string) {
	if !isHex(c, 64) {
		panic("commitment must be 64 lowercase hex characters")
	}
}

func isHex(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func vaultKey(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 12-len(s)) + s
}

func ownerKey(owner address, id uint64) string { return owner.String() + "/" + vaultKey(id) }

func now() int64           { return time.Now().Unix() }
func u64(x uint64) string  { return strconv.FormatUint(x, 10) }
func i64(x int64) string   { return strconv.FormatInt(x, 10) }
