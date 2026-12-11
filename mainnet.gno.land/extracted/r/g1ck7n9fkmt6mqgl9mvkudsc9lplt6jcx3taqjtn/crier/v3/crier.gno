// Package crier is a shared inbox for Gno.land.
//
// Any realm (or wallet) can leave a notice for any address. Crier records who
// sent it from the VM's own frame (cur.Previous()), so a notice that says it
// came from a realm really did. Storing a notice locks a storage deposit, paid
// by whoever's transaction created it; when the recipient dismisses it, the
// chain refunds that deposit to the recipient. Spam costs the sender and
// reading pays the reader, with no fee logic in this code.
//
// Storage layout, measured on onyx-1 (spikes/storagebench): one notice is one
// string in its inbox's []string, about 140 bytes. The same notice as a struct
// costs ~820 bytes, and as an avl.Tree entry ~2000 bytes.
package crier

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1ck7n9fkmt6mqgl9mvkudsc9lplt6jcx3taqjtn/crier/notice"
)

const (
	// MaxUnreadPerSender caps how many unread notices one sender can keep in
	// one inbox. Past it, new notices from that sender are dropped (not
	// panicked) so the sender's own transaction still goes through.
	MaxUnreadPerSender = 20
	// MaxInbox caps unread notices per inbox, so every operation on an
	// inbox stays bounded in gas.
	MaxInbox = 100
	// PageSize is how many notices an inbox page shows.
	PageSize = 20
)

// Notice is one notice, decoded. It is not what is stored: see encode.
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
}

type inbox struct {
	items    []string // encoded notices, oldest first
	muted    avl.Tree // sender -> true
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
	totalSent int
	totalGone int
	live      int
)

// Notify leaves a notice for `to`. It returns the notice id, or 0 when the
// notice was dropped (muted sender, too many unread from this sender, or a
// full inbox). Invalid input panics, because that is a bug in the caller.
//
// Call it from a crossing function of your realm with:
//
//	crier.Notify(cross(cur), to, "action", title, body, link)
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

	reason := ""
	switch {
	case ib.muted.Has(from):
		reason = "muted"
	case len(ib.items) >= MaxInbox:
		reason = "inbox full"
	case countFrom(ib, from) >= MaxUnreadPerSender:
		reason = "sender limit"
	}
	if reason != "" {
		st.dropped++
		chain.Emit("Dropped", "to", to.String(), "from", from, "reason", reason)
		return 0
	}

	nextID++
	ib.items = append(ib.items, encode(nextID, runtime.ChainHeight(), k, from, title, body, link))
	ib.received++
	st.sent++
	totalSent++
	live++

	chain.Emit("Noticed",
		"id", strconv.FormatUint(nextID, 10),
		"to", to.String(),
		"from", from,
		"kind", kind,
	)
	return nextID
}

// Dismiss removes one notice from your inbox. Removing it frees its storage,
// and the chain refunds that storage deposit to you, the caller.
func Dismiss(cur realm, id uint64) {
	caller := callerOf(cur)
	ib := inboxOf(caller, false)
	if ib == nil {
		panic("empty inbox")
	}
	idx := -1
	for i, s := range ib.items {
		if idOf(s) == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("no such notice in your inbox")
	}
	gone := ib.items[idx]
	// Build a new slice: re-slicing keeps the old backing array stored, and
	// then nothing is freed and nothing is refunded.
	kept := make([]string, 0, len(ib.items)-1)
	kept = append(kept, ib.items[:idx]...)
	kept = append(kept, ib.items[idx+1:]...)
	ib.items = kept
	cleared(ib, caller, []string{gone})
}

// DismissAll empties your inbox and returns how many notices it removed.
func DismissAll(cur realm) int {
	caller := callerOf(cur)
	ib := inboxOf(caller, false)
	if ib == nil || len(ib.items) == 0 {
		return 0
	}
	gone := ib.items
	ib.items = nil
	cleared(ib, caller, gone)
	return len(gone)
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
	sender = strings.TrimSpace(sender)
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
	return len(ib.items)
}

// IsMuted reports whether `addr` muted `sender`.
func IsMuted(addr address, sender string) bool {
	ib := inboxOf(addr, false)
	return ib != nil && ib.muted.Has(sender)
}

// Get returns notice `id` from the inbox of `addr`, or nil.
func Get(addr address, id uint64) *Notice {
	ib := inboxOf(addr, false)
	if ib == nil {
		return nil
	}
	for _, s := range ib.items {
		if idOf(s) == id {
			return decode(addr, s)
		}
	}
	return nil
}

// --- encoding ---
//
// A stored notice is one string: id, height, kind, from, title, body, link,
// separated by \x00. notice.Check rejects control characters in title and
// body, and CheckLink rejects anything <= ' ' in links, so \x00 never appears
// inside a field.

const sep = "\x00"

func encode(id uint64, height int64, k notice.Kind, from, title, body, link string) string {
	return strconv.FormatUint(id, 10) + sep + strconv.FormatInt(height, 10) + sep +
		string(k) + sep + from + sep + title + sep + body + sep + link
}

func decode(to address, s string) *Notice {
	f := strings.SplitN(s, sep, 7)
	if len(f) != 7 {
		panic("corrupt notice: " + s)
	}
	id, _ := strconv.ParseUint(f[0], 10, 64)
	h, _ := strconv.ParseInt(f[1], 10, 64)
	return &Notice{
		ID:       id,
		To:       to,
		Height:   h,
		Kind:     notice.Kind(f[2]),
		From:     f[3],
		FromCode: isRealm(f[3]),
		Title:    f[4],
		Body:     f[5],
		Link:     f[6],
	}
}

func idOf(s string) uint64 {
	i := strings.Index(s, sep)
	id, _ := strconv.ParseUint(s[:i], 10, 64)
	return id
}

func fromOf(s string) string {
	f := strings.SplitN(s, sep, 5)
	return f[3]
}

// isRealm tells a realm path from a wallet address. Package paths always
// contain a "/", bech32 addresses never do.
func isRealm(from string) bool {
	return strings.Contains(from, "/")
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

func countFrom(ib *inbox, from string) int {
	c := 0
	for _, s := range ib.items {
		if fromOf(s) == from {
			c++
		}
	}
	return c
}

func cleared(ib *inbox, to address, gone []string) {
	for _, s := range gone {
		from := fromOf(s)
		statsOf(from).dismissed++
		ib.cleared++
		totalGone++
		live--
		chain.Emit("Dismissed", "id", strconv.FormatUint(idOf(s), 10), "to", to.String(), "from", from)
	}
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
