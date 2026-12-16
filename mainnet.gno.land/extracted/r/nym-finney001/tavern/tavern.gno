// Package tavern is the Day 100 Tavern: a guestbook that only Day 100
// badge holders can sign.
//
// It is a small, complete example of building on the Day 100 badge. The
// tavern stores no list of members of its own: on every Sign it asks the
// Day 100 realm, through its public HasBadge and BadgeOf functions,
// whether the caller holds a badge and what its serial number is. Any
// other realm can gate a feature on the badge the same way, with one
// import and one function call.
//
// Each badge holder can leave one message, up to 280 characters, and can
// rewrite it later. The owner can hide a message that breaks the rules;
// hidden messages stay hidden even if rewritten. Signing is free, so a
// signature that sends coins along is refused.
//
// The page marks Founding holders (badges claimed on or before Day 100)
// with a second call, day100.IsFounding.
package tavern

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ownable/v0"

	"gno.land/r/nym-finney001/day100"
)

// MaxMessage is the longest message, in characters.
const MaxMessage = 280

var (
	ErrCoinsSent   = errors.New("tavern: signing is free, so send no coins with it")
	ErrNonUserCall = errors.New("tavern: sign directly from your wallet")
	ErrNoBadge     = errors.New("tavern: only Day 100 badge holders can sign; claim yours at the Day 100 realm first")
	ErrEmpty       = errors.New("tavern: write a message first")
	ErrTooLong     = errors.New("tavern: keep it to 280 characters")
	ErrHidden      = errors.New("tavern: your message was hidden by the owner")
	ErrNotFound    = errors.New("tavern: no message from that address")
)

// Entry is one signature in the guestbook.
type Entry struct {
	Addr    address
	Serial  int    // the signer's Day 100 badge number
	Message string // as written, before any formatting for display
	Height  int64
	Time    time.Time
	Edited  bool
	Hidden  bool
}

var (
	// byAddr: address string -> *Entry. order: zero-padded sequence -> address
	// string, so pages come out newest first in O(log n).
	byAddr avl.Tree
	order  avl.Tree
	seq    int
	owner  = ownable.NewWithAddress(address("g1z98djfjxyccp6hnlhehuprqq4xwtjkrlwqnkz0"))

	selfPath    string
	chainDomain = runtime.ChainDomain()
)

func init() {
	selfPath = unsafe.CurrentRealm().PkgPath()
}

// Sign leaves (or rewrites) the caller's message. The caller must call
// directly from a wallet and hold a Day 100 badge.
func Sign(cur realm, message string) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic(ErrNonUserCall)
	}
	if sentCoins() {
		panic(ErrCoinsSent)
	}
	addr := caller.Address()

	// The whole integration: one call into the Day 100 realm.
	serial, _, ok := day100.BadgeOf(addr)
	if !ok {
		panic(ErrNoBadge)
	}

	msg, err := cleanMessage(message)
	if err != nil {
		panic(err)
	}

	if v := byAddr.Get(addr.String()); v != nil {
		e := v.(*Entry)
		if e.Hidden {
			panic(ErrHidden)
		}
		e.Message = msg
		e.Height = runtime.ChainHeight()
		e.Time = time.Now()
		e.Edited = true
		chain.Emit("Edited", "address", addr.String(), "serial", strconv.Itoa(serial))
		return
	}

	seq++
	e := &Entry{Addr: addr, Serial: serial, Message: msg, Height: runtime.ChainHeight(), Time: time.Now()}
	byAddr.Set(addr.String(), e)
	order.Set(seqKey(seq), addr.String())
	chain.Emit("Signed", "address", addr.String(), "serial", strconv.Itoa(serial))
}

// Hide hides (true) or shows again (false) the message from addr. Owner only.
func Hide(cur realm, addr address, hidden bool) {
	owner.AssertOwnedBy(cur.Previous().Address())
	v := byAddr.Get(addr.String())
	if v == nil {
		panic(ErrNotFound)
	}
	v.(*Entry).Hidden = hidden
	chain.Emit("Hidden", "address", addr.String(), "hidden", strconv.FormatBool(hidden))
}

// HasSigned reports whether addr has a message in the guestbook.
func HasSigned(addr address) bool {
	return byAddr.Has(addr.String())
}

// EntryOf returns a copy of addr's entry.
func EntryOf(addr address) (Entry, bool) {
	v := byAddr.Get(addr.String())
	if v == nil {
		return Entry{}, false
	}
	return *(v.(*Entry)), true
}

// Count returns how many badge holders have signed.
func Count() int {
	return byAddr.Size()
}

// Owner returns the address that can hide messages.
func Owner() address {
	return owner.Owner()
}

// Newest returns up to n entries, newest first, skipping the first skip.
// Hidden entries are included, flagged, so callers decide what to show.
func Newest(skip, n int) []Entry {
	out := []Entry{}
	if n <= 0 || skip < 0 || skip >= order.Size() {
		return out
	}
	order.ReverseIterateByOffset(skip, n, func(_ string, v any) bool {
		out = append(out, *(byAddr.Get(v.(string)).(*Entry)))
		return false // keep going
	})
	return out
}

// cleanMessage trims the message, folds line breaks into spaces and
// enforces the length limit (in characters, not bytes).
func cleanMessage(s string) (string, error) {
	s = strings.Join(strings.Fields(s), " ")
	if s == "" {
		return "", ErrEmpty
	}
	if len([]rune(s)) > MaxMessage {
		return "", ErrTooLong
	}
	return s, nil
}

// seqKey zero-pads n so keys sort in arrival order.
func seqKey(n int) string {
	s := strconv.Itoa(n)
	return strings.Repeat("0", 10-len(s)) + s
}

// sentCoins reports whether the transaction sent coins along with the
// call. Signing is free, so such a signature is refused instead of
// leaving the coins stuck in this realm.
func sentCoins() bool {
	for _, c := range unsafe.OriginSend() {
		if c.Amount > 0 {
			return true
		}
	}
	return false
}
