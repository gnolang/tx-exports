package account

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/ed25519"
	"encoding/binary"
	"encoding/hex"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	keys "gno.land/r/nym-totient000/totient/keys/v2"
	totient "gno.land/r/nym-totient000/totient/v2"
)

// Claim links: gift GNOT to anyone, by link, before they have a wallet.
//
// The sender's browser makes a one-off ed25519 key pair (the link key) and
// puts its secret half in the link's #fragment, which browsers never send to
// a server. CreateClaim locks the attached GNOT under the public half.
//
// To claim, the recipient signs in with Google and makes two signatures:
//   - the session key authorizes "account:claim:<linkPub>" (proves the
//     Google identity, through totient/v2 Authorize);
//   - the link key signs ClaimMessage(chain, realm, linkPub, identity).
//
// The link signature names the identity, so a relayer or anyone watching
// the mempool cannot redirect the gift to themselves, the attack that makes
// a bare password link unsafe. The coins land in the recipient's Totient
// Account. The sender can cancel an unclaimed link at any time and get the
// coins back; claims also stop working at their expiry.
//
// A gift can be funded two ways: by a wallet (CreateClaim, with attached
// GNOT), or with no wallet at all from the sender's own Totient Account
// (GiftFromAccount, authorized by the sender's session key). Each sender has
// at most MaxOpenClaims open links, and can list and cancel them from chain
// even if the link itself is lost.
const (
	// MinClaimTTL and MaxClaimTTL bound how long a link stays claimable.
	MinClaimTTL int64 = 60 * 60
	MaxClaimTTL int64 = 30 * 24 * 60 * 60
	// MaxOpenClaims bounds the open links of one sender (wallet or identity).
	MaxOpenClaims = 10
)

// Claim is one open gift.
type Claim struct {
	Amount int64
	// Exactly one of Sender (a wallet) and SenderID (a Google identity) is set.
	Sender   address
	SenderID string
	Created  int64
	Expires  int64
}

func (c *Claim) from() string {
	if c.SenderID != "" {
		return c.SenderID
	}
	return c.Sender.String()
}

var (
	claims     avl.Tree // linkPubHex -> *Claim (open gifts only)
	usedLinks  avl.Tree // linkPubHex -> true (claimed or cancelled; never reusable)
	bySender   avl.Tree // sender + "/" + linkPubHex -> true (open links of a sender)
	claimsMade int
	claimsDone int
)

// ClaimAction is the action the recipient's session key signs.
func ClaimAction(linkPubHex string) string {
	return "account:claim:" + linkPubHex
}

// GiftAction is what a sender's session key signs to fund a link from the
// sender's own Totient Account.
func GiftAction(linkPubHex string, amount, ttlSeconds int64) string {
	return "account:gift:" + linkPubHex + ":" + strconv.FormatInt(amount, 10) + ":" + strconv.FormatInt(ttlSeconds, 10)
}

// CancelGiftAction is what a sender's session key signs to take a gift back.
func CancelGiftAction(linkPubHex string) string {
	return "account:ungift:" + linkPubHex
}

// ClaimMessage is what the link key signs: it binds this gift to one
// identity, on one chain and one realm.
func ClaimMessage(chainID, accountRealm, linkPubHex, identity string) []byte {
	var buf []byte
	buf = appendField(buf, []byte("totient/account/claim"))
	buf = appendField(buf, []byte(chainID))
	buf = appendField(buf, []byte(accountRealm))
	buf = appendField(buf, []byte(linkPubHex))
	return appendField(buf, []byte(identity))
}

// CreateClaim locks the attached ugnot under linkPubHex for ttlSeconds.
// Only a wallet calling directly can create one.
func CreateClaim(cur realm, linkPubHex string, ttlSeconds int64) int64 {
	if keys.Paused() {
		panic("account: key registry is paused")
	}
	if !cur.Previous().IsUserCall() {
		panic("account: direct wallet call required")
	}
	mustLinkKey(linkPubHex)
	checkNewClaim(linkPubHex, ttlSeconds, cur.Previous().Address().String())
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount < MinDeposit || sent[0].Amount > MaxBalance {
		panic("account: a claim link must hold only ugnot, 50000 to 5000000 ugnot")
	}
	amount := sent[0].Amount
	if amount > MaxTotalEscrow-totalEscrowed {
		panic("account: realm-wide 25 GNOT escrow cap reached")
	}
	ro := banker.NewReadonlyBanker()
	if ro.GetCoin(cur.Address(), "ugnot") < totalEscrowed+amount {
		panic("account: escrowed bank balance mismatch")
	}

	now := time.Now().Unix()
	totalEscrowed += amount
	return openClaim(linkPubHex, &Claim{Amount: amount, Sender: cur.Previous().Address(), Created: now, Expires: now + ttlSeconds})
}

// GiftFromAccount funds a link from the sender's own Totient Account, with
// no wallet: the sender's session key signs GiftAction. It counts toward the
// session's 2 GNOT spend cap, like Send and Transfer.
func GiftFromAccount(cur realm, linkPubHex string, amount, ttlSeconds int64, sessionPubHex string, seq int64, sigHex string) string {
	if keys.Paused() {
		panic("account: key registry is paused")
	}
	mustLinkKey(linkPubHex)
	if amount < MinDeposit || amount > MaxBalance {
		panic("account: a claim link must hold 50000 to 5000000 ugnot")
	}
	id := totient.Authorize(cross(cur), sessionPubHex, GiftAction(linkPubHex, amount, ttlSeconds), seq, sigHex)
	checkNewClaim(linkPubHex, ttlSeconds, id)
	bal := BalanceOf(id)
	if amount > bal {
		panic("account: insufficient balance")
	}
	spent := SessionSpentOf(sessionPubHex)
	if amount > MaxSessionSpend-spent {
		panic("account: exceeds 2 GNOT per-session spend cap")
	}

	setBalance(id, bal-amount)
	sessionSpent.Set(sessionPubHex, spent+amount)
	now := time.Now().Unix()
	openClaim(linkPubHex, &Claim{Amount: amount, SenderID: id, Created: now, Expires: now + ttlSeconds})
	return id
}

// ClaimGift moves an open gift into the Totient Account of the signed-in
// Google identity. A relayer can submit it: both signatures bind the call.
func ClaimGift(cur realm, linkPubHex, linkSigHex, sessionPubHex string, seq int64, sigHex string) string {
	if keys.Paused() {
		panic("account: key registry is paused")
	}
	pub := mustLinkKey(linkPubHex)
	c := getClaim(linkPubHex)
	if c == nil {
		panic("account: no open gift for this link (claimed, cancelled or never made)")
	}
	if time.Now().Unix() >= c.Expires {
		panic("account: this claim link has expired")
	}
	id := totient.Authorize(cross(cur), sessionPubHex, ClaimAction(linkPubHex), seq, sigHex)
	sig, err := hex.DecodeString(linkSigHex)
	if err != nil || len(sig) != 64 {
		panic("account: link signature must be 64 bytes of hex")
	}
	if !ed25519.Verify(pub, ClaimMessage(runtime.ChainID(), cur.PkgPath(), linkPubHex, id), sig) {
		panic("account: bad link signature")
	}
	bal := BalanceOf(id)
	if c.Amount > MaxBalance-bal {
		panic("account: recipient balance exceeds 5 GNOT cap")
	}

	setBalance(id, bal+c.Amount)
	closeClaim(linkPubHex, c)
	claimsDone++
	chain.Emit(
		"ClaimClaimed",
		"link", linkPubHex,
		"identity", id,
		"amount", strconv.FormatInt(c.Amount, 10),
	)
	return id
}

// CancelClaim returns an unclaimed gift to the wallet that made it.
func CancelClaim(cur realm, linkPubHex string) int64 {
	if keys.Paused() {
		panic("account: key registry is paused")
	}
	if !cur.Previous().IsUserCall() {
		panic("account: direct wallet call required")
	}
	c := getClaim(linkPubHex)
	if c == nil {
		panic("account: no open gift for this link (claimed, cancelled or never made)")
	}
	if c.SenderID != "" || cur.Previous().Address() != c.Sender {
		panic("account: only the wallet that made this link can cancel it")
	}

	closeClaim(linkPubHex, c)
	totalEscrowed -= c.Amount
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), c.Sender, chain.Coins{{Denom: "ugnot", Amount: c.Amount}})
	chain.Emit("ClaimCancelled", "link", linkPubHex, "to", c.Sender.String(), "amount", strconv.FormatInt(c.Amount, 10))
	return c.Amount
}

// CancelGift returns an unclaimed gift to the Totient Account that funded
// it, authorized by a session key of that same identity.
func CancelGift(cur realm, linkPubHex, sessionPubHex string, seq int64, sigHex string) int64 {
	if keys.Paused() {
		panic("account: key registry is paused")
	}
	c := getClaim(linkPubHex)
	if c == nil {
		panic("account: no open gift for this link (claimed, cancelled or never made)")
	}
	id := totient.Authorize(cross(cur), sessionPubHex, CancelGiftAction(linkPubHex), seq, sigHex)
	if c.SenderID == "" || id != c.SenderID {
		panic("account: only the account that made this link can cancel it")
	}
	bal := BalanceOf(id)
	if c.Amount > MaxBalance-bal {
		panic("account: recipient balance exceeds 5 GNOT cap")
	}

	closeClaim(linkPubHex, c)
	setBalance(id, bal+c.Amount)
	chain.Emit("ClaimCancelled", "link", linkPubHex, "to", id, "amount", strconv.FormatInt(c.Amount, 10))
	return c.Amount
}

// ClaimsBy lists the open links of a sender (a g1 address or an identity),
// as a JSON array of link public keys, so a lost link can still be cancelled.
func ClaimsBy(sender string) string {
	out := "["
	n := 0
	bySender.Iterate(sender+"/", sender+"0", func(k string, _ interface{}) bool {
		if n > 0 {
			out += ","
		}
		out += `"` + k[len(sender)+1:] + `"`
		n++
		return false
	})
	return out + "]"
}

// ClaimInfo describes a link for the claim page, as JSON:
// {"status":"open"|"used"|"none","amount":..,"sender":"g1..","expires":..}.
func ClaimInfo(linkPubHex string) string {
	if c := getClaim(linkPubHex); c != nil {
		status := "open"
		if time.Now().Unix() >= c.Expires {
			status = "expired"
		}
		return `{"status":"` + status + `","amount":` + strconv.FormatInt(c.Amount, 10) +
			`,"sender":"` + c.from() + `","expires":` + strconv.FormatInt(c.Expires, 10) + `}`
	}
	if usedLinks.Has(linkPubHex) {
		return `{"status":"used"}`
	}
	return `{"status":"none"}`
}

// OpenClaims is how many gifts are waiting to be claimed.
func OpenClaims() int { return claims.Size() }

func checkNewClaim(linkPubHex string, ttlSeconds int64, sender string) {
	if claims.Has(linkPubHex) || usedLinks.Has(linkPubHex) {
		panic("account: this link key was already used")
	}
	if ttlSeconds < MinClaimTTL || ttlSeconds > MaxClaimTTL {
		panic("account: a claim link must last 1 hour to 30 days")
	}
	if openBy(sender) >= MaxOpenClaims {
		panic("account: at most 10 open claim links per sender")
	}
}

func openBy(sender string) int {
	n := 0
	bySender.Iterate(sender+"/", sender+"0", func(string, interface{}) bool {
		n++
		return false
	})
	return n
}

func openClaim(linkPubHex string, c *Claim) int64 {
	claims.Set(linkPubHex, c)
	bySender.Set(c.from()+"/"+linkPubHex, true)
	claimsMade++
	chain.Emit(
		"ClaimCreated",
		"link", linkPubHex,
		"from", c.from(),
		"amount", strconv.FormatInt(c.Amount, 10),
		"expires", strconv.FormatInt(c.Expires, 10),
	)
	return c.Expires
}

func closeClaim(linkPubHex string, c *Claim) {
	claims.Remove(linkPubHex)
	bySender.Remove(c.from() + "/" + linkPubHex)
	usedLinks.Set(linkPubHex, true)
}

func getClaim(linkPubHex string) *Claim {
	v := claims.Get(linkPubHex)
	if v == nil {
		return nil
	}
	return v.(*Claim)
}

func mustLinkKey(h string) []byte {
	b, err := hex.DecodeString(h)
	if err != nil || len(b) != 32 || hex.EncodeToString(b) != h {
		panic("account: link key must be 32 bytes of lowercase hex")
	}
	return b
}

func appendField(buf, f []byte) []byte {
	var l [2]byte
	binary.BigEndian.PutUint16(l[:], uint16(len(f)))
	buf = append(buf, l[:]...)
	return append(buf, f...)
}
