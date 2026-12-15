// Package amplop implements Amplop: sealed gift envelopes (angpao) on
// Gno.land.
//
// An amplop is the envelope of money handed over at Lebaran, weddings and
// birthdays across Indonesia. Amplop puts it on-chain: a creator seals
// ugnot into an envelope for one named recipient, protected by a claim
// code only the recipient knows. Friends can top the envelope up together
// (a group gift), the recipient opens it with the code, and if nobody
// opens it before the expiry the creator reclaims every ugnot. No admin,
// no fee, no way for the creator to pull the gift back early.
//
// Security design:
//   - The realm stores only sha256(claim code) as lowercase hex, never the
//     code itself. Use a long random code; a short PIN can be brute forced
//     against the public hash.
//   - Claim requires BOTH the named recipient address and the code, so a
//     mempool watcher who sees the code in a pending claim transaction
//     cannot front-run it from another address.
//   - Every mutating entrypoint requires a direct user call
//     (runtime.AssertOriginCall + cur.Previous().IsUserCall) and reads
//     attached coins from unsafe.OriginSend, the pairing the Gno security
//     guide recommends. Payouts use a BankerTypeRealmSend banker, which
//     can only spend this realm's own address.
//   - State is marked final before any coin moves (checks-effects-
//     interactions), and each envelope pays out at most once: either the
//     recipient claims, or the creator reclaims after expiry, never both.
//   - The creator cannot cancel or reclaim before expiry. That is the
//     point of a sealed envelope: once given, it is given.
//
// API (called via `gnokey maketx call`, amounts in ugnot, -send attaches):
//
//	CreateEnvelope(recipient, codeHash, expirySeconds, message) int
//	TopUp(id)            anyone adds ugnot to an open envelope
//	Claim(id, code)      recipient opens the envelope
//	Reclaim(id)          creator takes back an expired, unclaimed envelope
//	Render(path)         gnoweb page ("" list, "<id>" detail)
package amplop

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"
)

// Denom is the only coin Amplop accepts and pays out.
const Denom = "ugnot"

const (
	minAmount     int64 = 1000      // 0.001 GNOT, anti-dust
	maxAmount     int64 = 100000000 // 100 GNOT per envelope, sanity cap
	minExpirySecs int64 = 60
	maxExpirySecs int64 = 365 * 24 * 60 * 60
	maxMessageLen       = 140
	maxTopUps           = 64 // bounded contributor list per envelope
)

// Envelope is one sealed gift.
type Envelope struct {
	ID        int
	Creator   address
	Recipient address
	CodeHash  string // sha256(claim code), lowercase hex, 64 chars
	Message   string
	Amount    int64 // ugnot currently sealed inside
	TopUps    int   // number of contributions (creator's first one counts)
	CreatedAt int64 // unix seconds
	ExpiresAt int64 // unix seconds; claim while now <= ExpiresAt
	Claimed   bool
	Reclaimed bool
}

var (
	envelopes  map[int]*Envelope
	nextID     int
	totalPaid  int64 // lifetime ugnot paid to recipients
	totalGifts int   // lifetime envelopes created
)

func ensureState() {
	if envelopes == nil {
		envelopes = make(map[int]*Envelope)
	}
}

func mustEnvelope(id int) *Envelope {
	e, ok := envelopes[id]
	if !ok {
		panic("unknown envelope")
	}
	return e
}

// sentUgnot validates the attached coins: exactly one ugnot coin.
func sentUgnot(sent chain.Coins) int64 {
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("attach exactly one ugnot amount with -send")
	}
	return sent[0].Amount
}

func validCodeHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for _, c := range h {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func hashCode(code string) string {
	sum := sha256.Sum256([]byte(code))
	return hex.EncodeToString(sum[:])
}

func sanitizeInline(s string) string {
	s = strings.ReplaceAll(s, "|", "/")
	s = strings.ReplaceAll(s, "`", "'")
	s = strings.ReplaceAll(s, "[", "(")
	s = strings.ReplaceAll(s, "]", ")")
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\r", " ")
	return s
}

func shortAddr(a address) string {
	s := string(a)
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}

// ---------------------------------------------------------------------------
// Entrypoints (thin guarded wrappers) + inner logic (unit-testable)
// ---------------------------------------------------------------------------

// NOTE: the origin-call guard is inlined in every entrypoint on purpose.
// runtime.AssertOriginCall and cur.Previous are frame-sensitive; a shared
// helper would make them resolve the wrong caller.

// CreateEnvelope seals the attached ugnot into a new envelope for
// recipient. codeHash is sha256(claim code) in lowercase hex; give the
// code itself to the recipient off-chain. Returns the envelope ID.
func CreateEnvelope(cur realm, recipient address, codeHash string, expirySeconds int64, message string) int {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	return createInner(caller.Address(), recipient, codeHash, expirySeconds, message, unsafe.OriginSend(), time.Now().Unix())
}

func createInner(caller, recipient address, codeHash string, expirySeconds int64, message string, sent chain.Coins, now int64) int {
	if recipient == address("") {
		panic("invalid recipient")
	}
	if recipient == caller {
		panic("recipient must not be the creator")
	}
	if !validCodeHash(codeHash) {
		panic("codeHash must be sha256(claim code) as 64 lowercase hex chars")
	}
	if expirySeconds < minExpirySecs || expirySeconds > maxExpirySecs {
		panic("expirySeconds out of range (60 .. 31536000)")
	}
	if len(message) > maxMessageLen {
		panic("message too long (max 140 chars)")
	}
	amount := sentUgnot(sent)
	if amount < minAmount || amount > maxAmount {
		panic("amount out of range (1000 .. 100000000 ugnot)")
	}
	ensureState()
	nextID++
	id := nextID
	envelopes[id] = &Envelope{
		ID:        id,
		Creator:   caller,
		Recipient: recipient,
		CodeHash:  codeHash,
		Message:   message,
		Amount:    amount,
		TopUps:    1,
		CreatedAt: now,
		ExpiresAt: now + expirySeconds,
	}
	totalGifts++
	return id
}

// TopUp adds the attached ugnot to an open envelope. Anyone may top up:
// that is how a group gift grows.
func TopUp(cur realm, id int) {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	topUpInner(id, unsafe.OriginSend(), time.Now().Unix())
}

func topUpInner(id int, sent chain.Coins, now int64) {
	e := mustEnvelope(id)
	if e.Claimed || e.Reclaimed {
		panic("envelope is already closed")
	}
	if now > e.ExpiresAt {
		panic("envelope has expired")
	}
	if e.TopUps >= maxTopUps {
		panic("envelope contributor limit reached")
	}
	amount := sentUgnot(sent)
	if amount < minAmount {
		panic("top-up below minimum (1000 ugnot)")
	}
	if e.Amount+amount > maxAmount {
		panic("envelope amount cap exceeded")
	}
	e.Amount += amount
	e.TopUps++
}

// Claim opens the envelope. Only the named recipient, only with the claim
// code, only before expiry. Pays the full sealed amount to the recipient.
func Claim(cur realm, id int, code string) int64 {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	to, amount := claimInner(caller.Address(), id, code, time.Now().Unix())
	pay(cur, to, amount)
	return amount
}

func claimInner(caller address, id int, code string, now int64) (address, int64) {
	e := mustEnvelope(id)
	if e.Claimed || e.Reclaimed {
		panic("envelope is already closed")
	}
	if now > e.ExpiresAt {
		panic("envelope has expired; the creator may reclaim it")
	}
	if caller != e.Recipient {
		panic("only the named recipient can claim")
	}
	if hashCode(code) != e.CodeHash {
		panic("wrong claim code")
	}
	amount := e.Amount
	e.Claimed = true
	e.Amount = 0
	totalPaid += amount
	return e.Recipient, amount
}

// Reclaim returns an expired, unclaimed envelope to its creator. Before
// expiry it always panics: a sealed gift cannot be taken back early.
func Reclaim(cur realm, id int) int64 {
	runtime.AssertOriginCall()
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("only a direct user call is allowed")
	}
	to, amount := reclaimInner(caller.Address(), id, time.Now().Unix())
	pay(cur, to, amount)
	return amount
}

func reclaimInner(caller address, id int, now int64) (address, int64) {
	e := mustEnvelope(id)
	if e.Claimed || e.Reclaimed {
		panic("envelope is already closed")
	}
	if caller != e.Creator {
		panic("only the creator can reclaim")
	}
	if now <= e.ExpiresAt {
		panic("envelope has not expired yet")
	}
	amount := e.Amount
	e.Reclaimed = true
	e.Amount = 0
	return e.Creator, amount
}

// pay sends ugnot from this realm's own address. State is already final
// when this runs, so a failed send reverts the whole transaction.
func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(Denom, amount)))
}

// ---------------------------------------------------------------------------
// Read functions
// ---------------------------------------------------------------------------

// Status returns "Open", "Claimed", "Reclaimed" or "Expired" for display.
// Expired means unclaimed past expiry: reclaimable by the creator.
func Status(id int) string {
	e := mustEnvelope(id)
	return statusOf(e, time.Now().Unix())
}

func statusOf(e *Envelope, now int64) string {
	if e.Claimed {
		return "Claimed"
	}
	if e.Reclaimed {
		return "Reclaimed"
	}
	if now > e.ExpiresAt {
		return "Expired"
	}
	return "Open"
}

// Stats returns (envelopes created, lifetime ugnot paid to recipients).
func Stats() (int, int64) {
	return totalGifts, totalPaid
}

// HashCode is a helper for creators: the codeHash to pass to
// CreateEnvelope for a given claim code. Prefer computing it off-chain so
// the code never appears in a transaction before the claim.
func HashCode(code string) string {
	return hashCode(code)
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

// Render is the gnoweb page. Render("") lists envelopes, Render("<id>")
// shows one. The claim code and its hash are never rendered.
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "Envelope not found."
	}
	e, ok := envelopes[id]
	if !ok {
		return "Envelope not found."
	}
	return renderOne(e)
}

func renderList() string {
	out := "# Amplop — sealed gift envelopes on Gno.land\n\n"
	out += "Seal ugnot into an envelope for someone, protected by a claim code. " +
		"Friends can top it up together. The recipient opens it with the code; " +
		"unopened envelopes return to the creator after expiry.\n\n"
	out += "Envelopes created: " + strconv.Itoa(totalGifts) +
		" · Paid to recipients: " + strconv.FormatInt(totalPaid, 10) + " ugnot\n\n"
	if len(envelopes) == 0 {
		return out + "No envelopes yet. Create one with CreateEnvelope(recipient, codeHash, expirySeconds, message) and -send ugnot.\n"
	}
	now := time.Now().Unix()
	for id := 1; id <= nextID; id++ {
		e, ok := envelopes[id]
		if !ok {
			continue
		}
		out += "- #" + strconv.Itoa(e.ID) + " " + statusOf(e, now) +
			" — " + strconv.FormatInt(e.Amount, 10) + " ugnot sealed" +
			" — for " + shortAddr(e.Recipient) +
			" — from " + shortAddr(e.Creator)
		if e.Message != "" {
			out += " — \"" + sanitizeInline(e.Message) + "\""
		}
		out += "\n"
	}
	return out
}

func renderOne(e *Envelope) string {
	out := "# Amplop #" + strconv.Itoa(e.ID) + "\n\n"
	out += "Status: " + statusOf(e, time.Now().Unix()) + "\n\n"
	out += "Sealed: " + strconv.FormatInt(e.Amount, 10) + " ugnot from " +
		strconv.Itoa(e.TopUps) + " contribution(s)\n\n"
	out += "From: " + string(e.Creator) + "\n\n"
	out += "For: " + string(e.Recipient) + "\n\n"
	out += "Expires at unix " + strconv.FormatInt(e.ExpiresAt, 10) + "\n\n"
	if e.Message != "" {
		out += "Message: \"" + sanitizeInline(e.Message) + "\"\n\n"
	}
	out += "Recipient: open it with Claim(id, code) before expiry. " +
		"Anyone: add to the gift with TopUp(id) and -send ugnot. " +
		"Creator: Reclaim(id) after expiry if unopened.\n"
	return out
}
