// Package bell is the on-chain half of Bellcote: notifications for Gno.land.
//
// Three things live here, and everything that decides who may reach whom is
// enforced on chain:
//
//  1. Watches. A user asks to hear about events another realm already emits
//     ("tell me when TallyPact emits MilestoneApproved with recipient = me").
//     No change to the watched realm is needed. The off-chain relay reads
//     watches from this realm's own events and matches them against the
//     tx-indexer.
//
//  2. Notices. An integrated realm calls Post(cross(cur), to, ...). Bellcote
//     reads the sender from the VM (cur.Previous()), so one realm can never
//     post as another, and users cannot post at all. A notice is delivered
//     only if the recipient allowed that realm, and only within rate limits.
//     Post never panics on a refused notice: it returns an error, so a
//     missing opt-in can never break the caller's transaction.
//
//  3. Channel links. A user proves they own a Telegram or Discord chat by
//     calling LinkChannel(sha256(code)) with a one-time code the bot gave
//     them. Only the hash is stored; chat IDs never touch the chain.
//
// Read receipts (Ack) let a recipient confirm on chain that they saw a
// notice, so integrators can see delivery, not just sending.
//
// Storage is paid by whoever signs the transaction, so each user's data lives
// in one record of plain lists, and the inbox is a fixed-size ring: once it
// is full, a new notice overwrites the oldest instead of growing storage.
package bell

import (
	"chain"
	"chain/runtime"
	"errors"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Limits. They bound storage per user and stop any one realm from flooding.
const (
	MaxTitleLen     = 140
	MaxKindLen      = 32
	MaxLinkLen      = 256
	MaxPathLen      = 256
	MaxNameLen      = 64
	InboxSize       = 50   // notices kept per recipient; a full inbox overwrites the oldest
	MaxWatches      = 32   // per user
	MaxAllowed      = 64   // allowed sender realms per user
	WindowBlocks    = 1000 // rate-limit window, in blocks
	MaxPerSender    = 500  // notices one realm may post per window, to everyone
	MaxPerRecipient = 20   // notices one realm may post per window, to one user
)

// Errors returned by Post. Post returns them instead of panicking so that an
// integrating realm's own transaction never fails because of Bellcote.
var (
	ErrNotRealm         = errors.New("bellcote: only deployed realms can post notices")
	ErrInvalidRecipient = errors.New("bellcote: invalid recipient address")
	ErrInvalidKind      = errors.New("bellcote: kind must be 1-32 chars of a-z, 0-9, _ or -")
	ErrInvalidTitle     = errors.New("bellcote: title must be 1-140 chars on one line")
	ErrInvalidLink      = errors.New("bellcote: link must be empty, https://..., or a /path")
	ErrNotAllowed       = errors.New("bellcote: recipient has not allowed this realm")
	ErrRateLimited      = errors.New("bellcote: rate limit reached, try again later")
)

// Notice is one message from a realm to a user, as returned to readers.
type Notice struct {
	ID     uint64
	To     address
	From   string // pkgpath of the sending realm, read from the VM
	Kind   string
	Title  string
	Link   string
	Height int64
	Read   bool
}

// Watch is a user's request to be told about another realm's events.
// AttrKey, if set, limits matches to events whose attribute AttrKey equals
// the owner's address (for example "recipient" or "claimer").
type Watch struct {
	ID        uint64
	PkgPath   string
	EventType string
	AttrKey   string
	Height    int64
}

// notice is the stored form; the recipient is implied by the inbox it is in.
type notice struct {
	id     uint64
	from   string
	kind   string
	title  string
	link   string
	height int64
	read   bool
}

// window counts notices in the current rate-limit window.
type window struct {
	start int64
	count int
}

// allowance is one realm a user lets message them, with that realm's
// per-recipient rate-limit window.
type allowance struct {
	sender string
	height int64
	win    window
}

// account holds everything Bellcote stores for one user.
type account struct {
	inbox    []notice // ring buffer of at most InboxSize
	head     int      // next slot to overwrite once the inbox is full
	allowed  []allowance
	watches  []Watch
	linkHash string
}

type senderStats struct {
	sent      uint64
	delivered uint64 // notices later acknowledged by their recipient
	win       window
}

var (
	accounts = avl.NewTree() // address string -> *account
	senders  = avl.NewTree() // sender pkgpath -> *senderStats

	lastNoticeID  uint64
	lastWatchID   uint64
	totalPosted   uint64
	totalRead     uint64
	activeWatches int
)

// ---- Notices (called by integrated realms) ----

// Post sends a notice from the calling realm to a user. Call it from your
// realm as bell.Post(cross(cur), to, kind, title, link).
//
// The sender is the calling realm, read from the VM. It returns the notice ID,
// or an error if the notice was refused. It never panics on a refusal.
func Post(cur realm, to address, kind, title, link string) (uint64, error) {
	prev := cur.Previous()
	if !prev.IsCode() || prev.IsUser() || prev.IsEphemeral() {
		return 0, ErrNotRealm
	}
	from := prev.PkgPath()

	if !to.IsValid() {
		return 0, ErrInvalidRecipient
	}
	if !validKind(kind) {
		return 0, ErrInvalidKind
	}
	if !validTitle(title) {
		return 0, ErrInvalidTitle
	}
	if !validLink(link) {
		return 0, ErrInvalidLink
	}

	acc := findAccount(to)
	if acc == nil {
		return 0, ErrNotAllowed
	}
	a := acc.findAllowance(from)
	if a == nil {
		return 0, ErrNotAllowed
	}

	height := runtime.ChainHeight()
	stats := getSenderStats(from)
	if !roomIn(&stats.win, height, MaxPerSender) || !roomIn(&a.win, height, MaxPerRecipient) {
		return 0, ErrRateLimited
	}
	stats.win.count++
	a.win.count++
	stats.sent++
	totalPosted++
	lastNoticeID++
	id := lastNoticeID

	acc.push(notice{id: id, from: from, kind: kind, title: title, link: link, height: height})

	chain.Emit("Notice",
		"id", strconv.FormatUint(id, 10),
		"to", to.String(),
		"from", from,
		"kind", kind,
		"title", title,
		"link", link,
	)
	return id, nil
}

// ---- Recipient actions (called by users) ----

// Allow lets a realm send you notices. sender is the realm's package path,
// for example "gno.land/r/acme/bounties".
func Allow(cur realm, sender string) {
	user := mustUser(cur)
	if !validRealmPath(sender) {
		panic("bellcote: sender must be a realm path like gno.land/r/...")
	}
	acc := getAccount(user)
	if acc.findAllowance(sender) != nil {
		return
	}
	if len(acc.allowed) >= MaxAllowed {
		panic("bellcote: too many allowed realms; revoke one first")
	}
	acc.allowed = append(acc.allowed, allowance{sender: sender, height: runtime.ChainHeight()})
	chain.Emit("SenderAllowed", "user", user.String(), "sender", sender)
}

// Revoke stops a realm from sending you notices.
func Revoke(cur realm, sender string) {
	user := mustUser(cur)
	acc := findAccount(user)
	if acc == nil {
		panic("bellcote: realm was not allowed")
	}
	for i, a := range acc.allowed {
		if a.sender == sender {
			acc.allowed = append(acc.allowed[:i], acc.allowed[i+1:]...)
			chain.Emit("SenderRevoked", "user", user.String(), "sender", sender)
			return
		}
	}
	panic("bellcote: realm was not allowed")
}

// Ack marks one of your notices as read.
func Ack(cur realm, id uint64) {
	user := mustUser(cur)
	acc := findAccount(user)
	if acc == nil {
		panic("bellcote: notice not found in your inbox")
	}
	n := acc.findNotice(id)
	if n == nil {
		panic("bellcote: notice not found in your inbox")
	}
	if n.read {
		return
	}
	n.read = true
	totalRead++
	if v := senders.Get(n.from); v != nil {
		v.(*senderStats).delivered++
	}
	chain.Emit("NoticeRead",
		"id", strconv.FormatUint(id, 10),
		"to", user.String(),
		"from", n.from,
	)
}

// ---- Watches (called by users) ----

// AddWatch asks to be told when pkgPath emits eventType. If attrKey is set,
// only events whose attrKey attribute equals your address match.
func AddWatch(cur realm, pkgPath, eventType, attrKey string) uint64 {
	user := mustUser(cur)
	if !validRealmPath(pkgPath) {
		panic("bellcote: pkgPath must be a realm path like gno.land/r/...")
	}
	if !validName(eventType, false) {
		panic("bellcote: eventType must be 1-64 chars of letters, digits, _ . : or -")
	}
	if !validName(attrKey, true) {
		panic("bellcote: attrKey must be up to 64 chars of letters, digits, _ . : or -")
	}
	acc := getAccount(user)
	if len(acc.watches) >= MaxWatches {
		panic("bellcote: too many watches; remove one first")
	}

	lastWatchID++
	id := lastWatchID
	acc.watches = append(acc.watches, Watch{
		ID:        id,
		PkgPath:   pkgPath,
		EventType: eventType,
		AttrKey:   attrKey,
		Height:    runtime.ChainHeight(),
	})
	activeWatches++

	chain.Emit("WatchAdded",
		"id", strconv.FormatUint(id, 10),
		"owner", user.String(),
		"pkg_path", pkgPath,
		"event_type", eventType,
		"attr_key", attrKey,
	)
	return id
}

// RemoveWatch deletes one of your watches.
func RemoveWatch(cur realm, id uint64) {
	user := mustUser(cur)
	acc := findAccount(user)
	if acc != nil {
		for i, w := range acc.watches {
			if w.ID == id {
				acc.watches = append(acc.watches[:i], acc.watches[i+1:]...)
				activeWatches--
				chain.Emit("WatchRemoved",
					"id", strconv.FormatUint(id, 10),
					"owner", user.String(),
				)
				return
			}
		}
	}
	panic("bellcote: watch not found among yours")
}

// ---- Channel links (called by users) ----

// LinkChannel records the sha256 (hex) of a one-time code from the Bellcote
// bot. The relay matches the hash to the chat that asked for the code. The
// chat ID itself never goes on chain.
func LinkChannel(cur realm, codeHash string) {
	user := mustUser(cur)
	if !validHash(codeHash) {
		panic("bellcote: codeHash must be 64 lowercase hex characters (sha256)")
	}
	getAccount(user).linkHash = codeHash
	chain.Emit("ChannelLinkRequested", "user", user.String(), "code_hash", codeHash)
}

// Unlink tells the relay to stop sending to your linked chats.
func Unlink(cur realm) {
	user := mustUser(cur)
	if acc := findAccount(user); acc != nil {
		acc.linkHash = ""
	}
	chain.Emit("ChannelUnlinked", "user", user.String())
}

// ---- Read-only queries (safe for other realms and the relay) ----

// IsAllowed reports whether user has allowed sender to post notices.
func IsAllowed(user address, sender string) bool {
	acc := findAccount(user)
	return acc != nil && acc.findAllowance(sender) != nil
}

// GetNotice returns a copy of one of user's stored notices.
func GetNotice(user address, id uint64) (Notice, bool) {
	acc := findAccount(user)
	if acc == nil {
		return Notice{}, false
	}
	n := acc.findNotice(id)
	if n == nil {
		return Notice{}, false
	}
	return n.export(user), true
}

// UnreadCount returns how many stored notices user has not acknowledged.
func UnreadCount(user address) int {
	acc := findAccount(user)
	if acc == nil {
		return 0
	}
	count := 0
	for _, n := range acc.inbox {
		if !n.read {
			count++
		}
	}
	return count
}

// IsLinked reports whether user has a channel link request on chain.
func IsLinked(user address) bool {
	acc := findAccount(user)
	return acc != nil && acc.linkHash != ""
}

// Stats returns totals: notices posted, notices read, active watches,
// and distinct sending realms.
func Stats() (posted, read uint64, watches, sendingRealms int) {
	return totalPosted, totalRead, activeWatches, senders.Size()
}

// ---- Internals ----

func mustUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUser() {
		panic("bellcote: this action must be signed by a user account")
	}
	return prev.Address()
}

func findAccount(user address) *account {
	if v := accounts.Get(user.String()); v != nil {
		return v.(*account)
	}
	return nil
}

func getAccount(user address) *account {
	if acc := findAccount(user); acc != nil {
		return acc
	}
	acc := &account{}
	accounts.Set(user.String(), acc)
	return acc
}

func (acc *account) findAllowance(sender string) *allowance {
	for i := range acc.allowed {
		if acc.allowed[i].sender == sender {
			return &acc.allowed[i]
		}
	}
	return nil
}

func (acc *account) findNotice(id uint64) *notice {
	for i := range acc.inbox {
		if acc.inbox[i].id == id {
			return &acc.inbox[i]
		}
	}
	return nil
}

// push adds a notice, overwriting the oldest once the inbox is full.
func (acc *account) push(n notice) {
	if len(acc.inbox) < InboxSize {
		acc.inbox = append(acc.inbox, n)
		acc.head = len(acc.inbox) % InboxSize
		return
	}
	acc.inbox[acc.head] = n
	acc.head = (acc.head + 1) % InboxSize
}

// newestFirst calls fn for each stored notice, newest first.
func (acc *account) newestFirst(fn func(n notice)) {
	size := len(acc.inbox)
	last := acc.head - 1
	if size < InboxSize {
		last = size - 1
	}
	for i := 0; i < size; i++ {
		fn(acc.inbox[(last-i+size)%size])
	}
}

func (n notice) export(to address) Notice {
	return Notice{
		ID:     n.id,
		To:     to,
		From:   n.from,
		Kind:   n.kind,
		Title:  n.title,
		Link:   n.link,
		Height: n.height,
		Read:   n.read,
	}
}

func getSenderStats(from string) *senderStats {
	if v := senders.Get(from); v != nil {
		return v.(*senderStats)
	}
	s := &senderStats{}
	senders.Set(from, s)
	return s
}

// roomIn resets w when its window has passed and reports whether one more
// notice fits under max.
func roomIn(w *window, height int64, max int) bool {
	// A window opens at the first notice after the previous one closed.
	if w.count == 0 || height-w.start >= WindowBlocks || height < w.start {
		w.start = height
		w.count = 0
	}
	return w.count < max
}

func validKind(s string) bool {
	if len(s) == 0 || len(s) > MaxKindLen {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '_' && c != '-' {
			return false
		}
	}
	return true
}

func validTitle(s string) bool {
	if len(s) == 0 || len(s) > MaxTitleLen {
		return false
	}
	return !strings.ContainsAny(s, "\n\r")
}

func validLink(s string) bool {
	if s == "" {
		return true
	}
	// Characters that could break out of a markdown link or an HTML attribute.
	if len(s) > MaxLinkLen || strings.ContainsAny(s, " \n\r\t\"'<>`()[]\\") {
		return false
	}
	return strings.HasPrefix(s, "https://") || (strings.HasPrefix(s, "/") && !strings.HasPrefix(s, "//"))
}

func validRealmPath(s string) bool {
	if len(s) > MaxPathLen || !strings.HasPrefix(s, "gno.land/r/") || len(s) <= len("gno.land/r/") {
		return false
	}
	return !strings.ContainsAny(s, " \n\r\t|")
}

func validName(s string, allowEmpty bool) bool {
	if s == "" {
		return allowEmpty
	}
	if len(s) > MaxNameLen {
		return false
	}
	for _, c := range s {
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '_' || c == '.' || c == ':' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

func validHash(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9') && !(c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}
