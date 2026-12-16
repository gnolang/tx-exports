// Package cachet lets anyone send GNOT to an email address, and lets any realm
// gate access by a real internet domain. Both rest on DKIM signatures checked
// inside GnoVM by gno.land/p/<addr>/dkim: no attester bot, no oracle, no
// backend.
//
// The proof is an email the user sends themselves with the subject
// "cachet:<their gno address>". Their provider signs it with DKIM; the realm
// verifies the signature against a registry of provider keys, reads the
// signed From address, and checks that the signed Subject names the caller.
// Because the Subject is signed and must name the caller, a copied email or a
// replayed transaction is useless to anyone else.
package cachet

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

// SubjectPrefix, followed directly by the caller's address, is what the
// signed Subject must be.
const SubjectPrefix = "cachet:"

var (
	admin address = "g14c68dk4thcz9kp832xxz88eyn37kwrgdq96k6m"

	keys     avl.Tree // "domain/selector" -> *KeyEntry
	drops    avl.Tree // dropKey(id) -> *Drop
	badges   avl.Tree // address -> *Badge
	byEmail  avl.Tree // badge identity hash -> address (one badge per mailbox)
	byDomain avl.Tree // domain -> *avl.Tree(address -> true)

	nextDropID uint64 = 1
	stats      Stats
	feed       []Activity // most recent last, capped
)

// Stats are public counters shown on the home page.
type Stats struct {
	Drops         int
	DropsClaimed  int
	DropsRefunded int
	UgnotSent     int64
	UgnotClaimed  int64
	Badges        int
	Verifications int
	Keys          int
}

// Activity is one entry of the public feed. It never holds an email address.
type Activity struct {
	Kind string
	Text string
	Time int64
}

const maxFeed = 20

func record(kind, text string) {
	feed = append(feed, Activity{Kind: kind, Text: text, Time: now()})
	if len(feed) > maxFeed {
		feed = feed[len(feed)-maxFeed:]
	}
}

func now() int64 { return time.Now().Unix() }

// ---------------------------------------------------------------- admin

// Admin returns the current admin address.
func Admin() address { return admin }

// TransferAdmin hands the admin role to another address.
func TransferAdmin(cur realm, to address) {
	assertCurrent(cur)
	assertAdmin(cur)
	if !to.IsValid() {
		panic("invalid address")
	}
	admin = to
	chain.Emit("AdminTransferred", "to", to.String())
}

func assertCurrent(cur realm) {
	if !cur.IsCurrent() {
		panic("spoofed realm")
	}
}

func assertAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic("admin only")
	}
}

// ---------------------------------------------------------------- coins

const denom = "ugnot"

// received returns the ugnot sent with a direct user call. The IsUserCall
// guard and the OriginSend read must stay together: only for a pure EOA call
// is OriginSend guaranteed to have landed at this realm.
func received(cur realm) int64 {
	if !cur.Previous().IsUserCall() {
		panic("must be called directly by a user (maketx call)")
	}
	sent := originSend()
	var amt int64
	for _, c := range sent {
		if c.Denom != denom {
			panic("only " + denom + " is accepted")
		}
		amt += c.Amount
	}
	return amt
}

// originSend is only read behind the IsUserCall guard in received.
func originSend() chain.Coins { return unsafe.OriginSend() }

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// ---------------------------------------------------------------- helpers

func sha256Hex(s string) string {
	h := sha256.Sum256([]byte(s))
	return hex.EncodeToString(h[:])
}

func isHex(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// normEmail is the normalization shared with the web client for drop
// commitments: trim and lowercase, nothing else.
func normEmail(e string) string { return strings.ToLower(strings.TrimSpace(e)) }

// mailboxID is the identity used to keep one badge per mailbox. It strips
// "+tag" sub-addressing everywhere, and dots for Gmail, so aliases of one
// inbox count once. It is hashed before being stored.
func mailboxID(email string) string {
	at := strings.LastIndex(email, "@")
	local, dom := email[:at], email[at+1:]
	if i := strings.Index(local, "+"); i > 0 {
		local = local[:i]
	}
	if dom == "googlemail.com" {
		dom = "gmail.com"
	}
	if dom == "gmail.com" {
		local = strings.ReplaceAll(local, ".", "")
	}
	return local + "@" + dom
}

// subjectNames reports whether the signed subject binds the proof to addr.
// The subject (already unfolded and trimmed) must be exactly
// "cachet:<addr>": a reply or an auto-reply ("Re: cachet:g1…",
// "Automatic reply: cachet:g1…") to a message someone else wrote must not
// count as a proof from the mailbox that sent it.
func subjectNames(subject string, addr address) bool {
	return strings.ToLower(subject) == SubjectPrefix+addr.String()
}
