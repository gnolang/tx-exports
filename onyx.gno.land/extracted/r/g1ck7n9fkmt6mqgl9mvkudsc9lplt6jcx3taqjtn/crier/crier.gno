// Package crier is a shared inbox for Gno.land.
//
// Any realm (or wallet) can leave a notice for any address. Crier records who
// sent it from the VM's own frame (cur.Previous()), so a notice that says it
// came from a realm really did. Storing a notice locks a storage deposit, paid
// by whoever's transaction created it; when the recipient dismisses it, the
// chain refunds that deposit to the recipient. Spam costs the sender and
// reading pays the reader, with no fee logic in this code.
package crier

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/notice"
)

const (
	// MaxUnreadPerSender caps how many unread notices one sender can keep in
	// one inbox. Past it, new notices from that sender are dropped (not
	// panicked) so the sender's own transaction still goes through.
	MaxUnreadPerSender = 20
	// MaxDismissBatch bounds DismissAll so it always fits in a block's gas.
	MaxDismissBatch = 50
	// PageSize is how many notices an inbox page shows.
	PageSize = 20
)

// Notice is one stored message.
type Notice struct {
	ID       uint64
	To       address
	From     string // realm package path, or g1 address for a wallet
	FromCode bool   // true when From is a realm
	Kind     notice.Kind
	Title    string
	Body     string
	Link     string
	Height   int64
	Time     int64 // unix seconds
}

type inbox struct {
	notices  avl.Tree // padded id -> *Notice
	muted    avl.Tree // sender -> true
	perFrom  avl.Tree // sender -> int unread
	channel  string   // sha256 hex commitment of a delivery code, or ""
	received int
	cleared  int
}

type senderStats struct {
	sent      int
	dropped   int
	dismissed int
}

var (
	nextID    uint64
	inboxes   avl.Tree // address string -> *inbox
	senders   avl.Tree // sender -> *senderStats
	byID      avl.Tree // padded id -> *Notice (live notices only)
	totalSent int
	totalGone int
)

// Notify leaves a notice for `to`. It returns the notice id, or 0 when the
// notice was dropped (muted sender, or too many unread from this sender).
// Invalid input panics, because that is a bug in the calling code.
//
// Call it from your realm with: crier.Notify(cross, to, "action", title, body, link)
func Notify(cur realm, to address, kind, title, body, link string) uint64 {
	prev := cur.Previous()
	if prev.IsEphemeral() {
		panic("notify from a realm or a wallet, not a maketx run script")
	}
	from, fromCode := senderOf(prev.IsUserCall(), prev.Address(), prev.PkgPath())

	if !to.IsValid() {
		panic("invalid recipient address")
	}
	if !fromCode && from == to.String() {
		panic("cannot notify yourself")
	}
	k := notice.Kind(kind)
	title = strings.TrimSpace(title)
	if msg := notice.Check(k, title, body, link); msg != "" {
		panic(msg)
	}

	st := statsOf(from)
	ib := inboxOf(to, true)

	if ib.muted.Has(from) {
		st.dropped++
		chain.Emit("Dropped", "to", to.String(), "from", from, "reason", "muted")
		return 0
	}
	unread := countOf(&ib.perFrom, from)
	if unread >= MaxUnreadPerSender {
		st.dropped++
		chain.Emit("Dropped", "to", to.String(), "from", from, "reason", "full")
		return 0
	}

	nextID++
	n := &Notice{
		ID:       nextID,
		To:       to,
		From:     from,
		FromCode: fromCode,
		Kind:     k,
		Title:    title,
		Body:     body,
		Link:     link,
		Height:   runtime.ChainHeight(),
		Time:     time.Now().Unix(),
	}
	key := padID(n.ID)
	ib.notices.Set(key, n)
	byID.Set(key, n)
	ib.perFrom.Set(from, unread+1)
	ib.received++
	st.sent++
	totalSent++

	chain.Emit("Noticed",
		"id", strconv.FormatUint(n.ID, 10),
		"to", to.String(),
		"from", from,
		"kind", kind,
	)
	return n.ID
}

// Dismiss removes one notice from your inbox. Removing it frees its storage,
// and the chain refunds that storage deposit to you, the caller.
func Dismiss(cur realm, id uint64) {
	caller := callerOf(cur)
	ib := inboxOf(caller, false)
	if ib == nil {
		panic("empty inbox")
	}
	if !remove(ib, padID(id)) {
		panic("no such notice in your inbox")
	}
}

// DismissAll removes up to MaxDismissBatch of your oldest notices and
// returns how many it removed.
func DismissAll(cur realm) int {
	caller := callerOf(cur)
	ib := inboxOf(caller, false)
	if ib == nil {
		return 0
	}
	keys := []string{}
	ib.notices.Iterate("", "", func(k string, _ any) bool {
		keys = append(keys, k)
		return len(keys) >= MaxDismissBatch
	})
	for _, k := range keys {
		remove(ib, k)
	}
	return len(keys)
}

// Mute drops every future notice from `sender` (a realm path such as
// "gno.land/r/foo/bar", or a g1 address). Existing notices stay.
func Mute(cur realm, sender string) {
	caller := callerOf(cur)
	sender = strings.TrimSpace(sender)
	if sender == "" || len(sender) > 256 {
		panic("invalid sender")
	}
	inboxOf(caller, true).muted.Set(sender, true)
	chain.Emit("Muted", "who", caller.String(), "sender", sender)
}

// Unmute lets `sender` reach you again.
func Unmute(cur realm, sender string) {
	caller := callerOf(cur)
	if ib := inboxOf(caller, false); ib != nil {
		ib.muted.Remove(sender)
	}
	chain.Emit("Unmuted", "who", caller.String(), "sender", sender)
}

// BindChannel stores the sha256 (hex) of a one-time code you got from a
// delivery bot. The bot sees the event, matches the hash, and starts
// delivering to you. Only the hash is on chain: no handle, no chat id.
func BindChannel(cur realm, commitment string) {
	caller := callerOf(cur)
	if !isHex64(commitment) {
		panic("commitment must be 64 lowercase hex characters (sha256)")
	}
	inboxOf(caller, true).channel = commitment
	chain.Emit("ChannelBound", "who", caller.String(), "commitment", commitment)
}

// UnbindChannel stops delivery to any bot bound to your inbox.
func UnbindChannel(cur realm) {
	caller := callerOf(cur)
	if ib := inboxOf(caller, false); ib != nil {
		ib.channel = ""
	}
	chain.Emit("ChannelUnbound", "who", caller.String())
}

// --- read-only getters (vm/qeval) ---

// Unread returns how many notices `addr` has.
func Unread(addr address) int {
	ib := inboxOf(addr, false)
	if ib == nil {
		return 0
	}
	return ib.notices.Size()
}

// IsMuted reports whether `addr` muted `sender`.
func IsMuted(addr address, sender string) bool {
	ib := inboxOf(addr, false)
	return ib != nil && ib.muted.Has(sender)
}

// Get returns a live notice by id, or nil.
func Get(id uint64) *Notice {
	v := byID.Get(padID(id))
	if v == nil {
		return nil
	}
	n := *v.(*Notice) // copy: callers cannot change stored state
	return &n
}

// --- helpers ---

func senderOf(isUser bool, addr address, pkgPath string) (string, bool) {
	if isUser {
		return addr.String(), false
	}
	return pkgPath, true
}

func callerOf(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("call this directly from your wallet")
	}
	return prev.Address()
}

func inboxOf(addr address, create bool) *inbox {
	v := inboxes.Get(addr.String())
	if v != nil {
		return v.(*inbox)
	}
	if !create {
		return nil
	}
	ib := &inbox{}
	inboxes.Set(addr.String(), ib)
	return ib
}

func statsOf(from string) *senderStats {
	v := senders.Get(from)
	if v != nil {
		return v.(*senderStats)
	}
	st := &senderStats{}
	senders.Set(from, st)
	return st
}

func countOf(t *avl.Tree, k string) int {
	v := t.Get(k)
	if v == nil {
		return 0
	}
	return v.(int)
}

func remove(ib *inbox, key string) bool {
	v, ok := ib.notices.Remove(key)
	if !ok {
		return false
	}
	n := v.(*Notice)
	byID.Remove(key)
	c := countOf(&ib.perFrom, n.From) - 1
	if c <= 0 {
		ib.perFrom.Remove(n.From)
	} else {
		ib.perFrom.Set(n.From, c)
	}
	ib.cleared++
	statsOf(n.From).dismissed++
	totalGone++
	chain.Emit("Dismissed", "id", strconv.FormatUint(n.ID, 10), "to", n.To.String(), "from", n.From)
	return true
}

func padID(id uint64) string {
	s := strconv.FormatUint(id, 10)
	return strings.Repeat("0", 20-len(s)) + s
}

func isHex64(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, r := range s {
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f') {
			return false
		}
	}
	return true
}
