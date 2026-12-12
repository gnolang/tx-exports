// Package stampback keeps short postcards whose storage deposit works as a
// stamp that the addressee collects.
//
// Leaving a postcard stores it in this realm, so the chain locks a storage
// deposit from the account that signed the transaction. Deleting a postcard
// frees its bytes, and the chain refunds the deposit for freed bytes to the
// account that signed the deleting transaction. This realm decides only who
// may delete which postcard, and when:
//
//   - the addressee, at any time (PickUp);
//   - the account that posted it, once it has expired (Reclaim);
//   - anyone, once it has been expired for GraceHours (Sweep).
//
// The realm never holds or moves coins: it imports no banker. Every payment
// in this package is the chain's own storage-deposit accounting.
//
// Notify lets another realm leave a postcard. Such a postcard shows the
// calling realm's package path as its sender, its deposit is paid by
// whoever signed the outer transaction, and nobody can Reclaim it: after
// expiry and grace it can only be swept.
package stampback

import (
	"chain"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"gno.land/p/nt/avl/v0"
)

const (
	MaxTextBytes = 280 // longest postcard text, in bytes
	MinTTLHours  = 1   // shortest lifetime a sender may choose
	MaxTTLHours  = 720 // longest lifetime a sender may choose (30 days)
	GraceHours   = 24  // after expiry, how long only the sender may Reclaim
	InboxCap     = 64  // most postcards one address can have waiting
	SenderCap    = 8   // most postcards one sender can have waiting in one inbox
)

// Sender kinds, stored as the first byte of a record.
const (
	byAccount = 'a'
	byRealm   = 'r'
)

var (
	// cards holds every waiting postcard, one AVL node each.
	// key:   "<to>/<id as 10 digits>", so one inbox is one key range
	// value: "<kind>|<from>|<posted unix>|<expires unix>|<text>"
	// One node per postcard keeps each postcard's bytes separate, so a
	// pickup frees the bytes its own post added (see README, "Refund error").
	cards avl.Tree

	lastID uint64

	// Running totals for the home page.
	nPosted, nPickedUp, nReclaimed, nSwept int
)

// Post leaves a postcard for `to` and returns its id. It must be called
// directly by an account (gnokey maketx call, or a wallet), so the sender
// shown on the postcard is the account that pays its deposit. text is 1 to
// MaxTextBytes bytes of UTF-8; ttlHours is MinTTLHours to MaxTTLHours.
func Post(cur realm, to address, text string, ttlHours int) uint64 {
	from := accountCaller("Post", cur)
	if to == from {
		panic("stampback: Post: you cannot send a postcard to yourself")
	}
	if to == cur.Address() {
		panic("stampback: Post: this realm's own address cannot pick postcards up")
	}
	return leave(byAccount, string(from), to, text, ttlHours)
}

// Notify leaves a postcard for `to` on behalf of the calling realm and
// returns its id. It accepts only calls from another realm's code; accounts
// use Post. The postcard names the calling realm's package path as its
// sender. Its deposit is paid by whoever signed the outer transaction, and
// it cannot be reclaimed: once expired for GraceHours, anyone may Sweep it.
func Notify(cur realm, to address, text string, ttlHours int) uint64 {
	addr, pkgPath := realmCaller("Notify", cur)
	if to == addr {
		panic("stampback: Notify: a realm cannot send a postcard to its own address")
	}
	return leave(byRealm, pkgPath, to, text, ttlHours)
}

// PickUp deletes postcard `id` from the caller's own inbox. The chain then
// refunds the deposit for the freed bytes to the caller. It must be called
// directly by the addressee's account; the inbox is taken from the caller,
// so nobody can name someone else's postcard here.
func PickUp(cur realm, id uint64) {
	me := accountCaller("PickUp", cur)
	raw, ok := cards.Remove(keyOf(me, id))
	if !ok {
		panic("stampback: PickUp: no postcard #" + strconv.FormatUint(id, 10) + " is waiting for you")
	}
	c := decode(keyOf(me, id), raw.(string))
	nPickedUp++
	chain.Emit("PickedUp", "id", strconv.FormatUint(id, 10), "to", string(me), "from", c.from)
}

// Reclaim deletes an expired postcard that the caller posted, so the chain
// refunds its deposit to the caller. Only postcards left with Post can be
// reclaimed, and only by the account that posted them.
func Reclaim(cur realm, to address, id uint64) {
	me := accountCaller("Reclaim", cur)
	key := keyOf(to, id)
	c := mustGet("Reclaim", key)
	if c.kind != byAccount {
		panic("stampback: Reclaim: postcards left by a realm cannot be reclaimed; anyone may sweep this one from " + stamp(c.expires+GraceHours*3600))
	}
	if c.from != string(me) {
		panic("stampback: Reclaim: only the account that posted this postcard can take it back")
	}
	if now() < c.expires {
		panic("stampback: Reclaim: this postcard has not expired; it expires " + stamp(c.expires))
	}
	cards.Remove(key)
	nReclaimed++
	chain.Emit("Reclaimed", "id", strconv.FormatUint(id, 10), "to", string(to), "from", c.from)
}

// Sweep deletes a postcard that has been expired for at least GraceHours,
// so the chain refunds its deposit to the caller, whoever that is.
func Sweep(cur realm, to address, id uint64) {
	me := accountCaller("Sweep", cur)
	key := keyOf(to, id)
	c := mustGet("Sweep", key)
	if open := c.expires + GraceHours*3600; now() < open {
		panic("stampback: Sweep: this postcard can be swept from " + stamp(open))
	}
	cards.Remove(key)
	nSwept++
	chain.Emit("Swept", "id", strconv.FormatUint(id, 10), "to", string(to), "from", c.from, "by", string(me))
}

// Postcard is a copy of one waiting postcard, for other realms and tools.
type Postcard struct {
	ID      uint64
	To      address
	From    string // the posting account, or the package path of the realm that called Notify
	ByRealm bool   // true if left with Notify
	Posted  int64  // unix seconds
	Expires int64  // unix seconds; Reclaim opens here, Sweep opens GraceHours later
	Text    string
}

// Get returns a copy of postcard `id` addressed to `to`, if it is waiting.
func Get(to address, id uint64) (Postcard, bool) {
	raw := cards.Get(keyOf(to, id))
	if raw == nil {
		return Postcard{}, false
	}
	c := decode(keyOf(to, id), raw.(string))
	return Postcard{
		ID:      c.id,
		To:      c.to,
		From:    c.from,
		ByRealm: c.kind == byRealm,
		Posted:  c.posted,
		Expires: c.expires,
		Text:    c.text,
	}, true
}

// Waiting returns how many postcards are waiting for `to` (at most InboxCap).
func Waiting(to address) int {
	n, _ := countInbox(to, "")
	return n
}

// Totals returns how many postcards were ever posted, and how many left by
// each of the three ways out.
func Totals() (posted, pickedUp, reclaimed, swept int) {
	return nPosted, nPickedUp, nReclaimed, nSwept
}

// accountCaller returns the account that called the crossing function whose
// realm value is rlm. It panics unless rlm is the live realm value of that
// call and the call came straight from a transaction signed by an account:
// not through another realm, and not through a `maketx run` script.
func accountCaller(fn string, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("stampback: " + fn + ": stale realm value")
	}
	prev := rlm.Previous()
	if !prev.IsUserCall() {
		panic("stampback: " + fn + ": must be called directly by an account, not through a realm or a script")
	}
	return prev.Address()
}

// realmCaller returns the address and package path of the realm whose code
// called the crossing function whose realm value is rlm. It panics for calls
// by an account, including `maketx run` scripts, which run as the signer.
func realmCaller(fn string, rlm realm) (address, string) {
	if !rlm.IsCurrent() {
		panic("stampback: " + fn + ": stale realm value")
	}
	prev := rlm.Previous()
	if prev.IsUser() {
		panic("stampback: " + fn + ": only another realm's code may call Notify; accounts use Post")
	}
	return prev.Address(), prev.PkgPath()
}

func leave(kind byte, from string, to address, text string, ttlHours int) uint64 {
	if !to.IsValid() {
		panic("stampback: the addressee is not a valid address")
	}
	if len(text) == 0 || len(text) > MaxTextBytes {
		panic("stampback: the text must be 1 to " + strconv.Itoa(MaxTextBytes) + " bytes long")
	}
	if !utf8.ValidString(text) || strings.TrimSpace(text) == "" {
		panic("stampback: the text must be readable UTF-8 and not only spaces")
	}
	if ttlHours < MinTTLHours || ttlHours > MaxTTLHours {
		panic("stampback: ttlHours must be " + strconv.Itoa(MinTTLHours) + " to " + strconv.Itoa(MaxTTLHours))
	}
	total, mine := countInbox(to, from)
	if total >= InboxCap {
		panic("stampback: this inbox already has " + strconv.Itoa(InboxCap) + " postcards waiting")
	}
	if mine >= SenderCap {
		panic("stampback: you already have " + strconv.Itoa(SenderCap) + " postcards waiting in this inbox")
	}

	lastID++
	posted := now()
	expires := posted + int64(ttlHours)*3600
	cards.Set(keyOf(to, lastID), encode(kind, from, posted, expires, text))
	nPosted++
	chain.Emit("Posted",
		"id", strconv.FormatUint(lastID, 10),
		"to", string(to),
		"from", from,
		"byRealm", strconv.FormatBool(kind == byRealm),
		"expires", strconv.FormatInt(expires, 10),
	)
	return lastID
}

// countInbox counts the postcards waiting for `to`, and how many of them
// came from `from`. It stops at InboxCap, which no inbox can exceed.
//
// Gas matters here: visiting one postcard costs about 70k gas, so the
// sender test is a single string comparison rather than a parse.
func countInbox(to address, from string) (total, mine int) {
	start, end := inboxRange(to)
	cards.Iterate(start, end, func(_ string, v any) bool {
		total++
		if from != "" && sentBy(v.(string), from) {
			mine++
		}
		return total >= InboxCap
	})
	return total, mine
}

func mustGet(fn, key string) card {
	raw := cards.Get(key)
	if raw == nil {
		panic("stampback: " + fn + ": no such postcard is waiting")
	}
	return decode(key, raw.(string))
}

func now() int64 { return time.Now().Unix() }

func stamp(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC")
}
