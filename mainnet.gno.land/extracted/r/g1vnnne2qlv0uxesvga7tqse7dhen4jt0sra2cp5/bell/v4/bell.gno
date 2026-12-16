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
//     calling LinkChannel(sha256(code + ":" + their address)) with a secret
//     one-time code the bot gave them. Only the hash is stored; chat IDs
//     never touch the chain, and because the hash names the signer, one
//     copied from someone else's transaction is useless.
//
// Read receipts (Ack) let a recipient confirm on chain that they saw a
// notice, so integrators can see delivery, not just sending.
//
// Storage is paid by whoever signs the transaction, and refunded to whoever
// frees it. Each notice is stored as one packed string (about a quarter of
// the space a struct takes), so a notice costs little, and a reader who
// dismisses or clears notices gets their storage deposit back. The inbox has
// a fixed size, but an unread notice is never overwritten: when the inbox is
// full, the oldest read notice makes room, and if every notice is unread the
// new one is refused and the sender is told why.
//
// Watches can name a shared package too, not only a realm, so one watch on
// gno.land/p/nt/grc20/v0 Transfer with attrKey "to" means "tell me whenever
// I receive any token".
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
	InboxSize       = 50   // notices kept per recipient; unread ones are never overwritten
	MaxWatches      = 32   // per user
	MaxAllowed      = 64   // allowed sender realms per user
	WindowBlocks    = 1000 // rate-limit window, in blocks
	MaxPerRecipient = 20   // notices one realm may post per window, to one user
	// MaxUnreadPerSender keeps one realm from filling an inbox: it may hold at
	// most this many unread notices in it, so other senders always have room.
	MaxUnreadPerSender = 20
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
	ErrInboxFull        = errors.New("bellcote: recipient's inbox is full of unread notices")
	ErrTooManyUnread    = errors.New("bellcote: recipient already has too many unread notices from this realm")
)

// Reasons given in NoticeRefused events, so a sending realm can see why a
// notice didn't go out.
const (
	reasonNotAllowed  = "not_allowed"
	reasonRateLimited = "rate_limited"
	reasonInboxFull   = "inbox_full"
	reasonTooMany     = "too_many_unread"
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

// notice is the unpacked form; the recipient is implied by the inbox it is
// in. Stored, it is one string (see pack).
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
	inbox    []string // packed notices, oldest first, at most InboxSize
	allowed  []allowance
	watches  []Watch
	linkHash string
}

type senderStats struct {
	sent       uint64
	delivered  uint64 // notices later read or dismissed by their recipient
	notAllowed uint64 // refused: the recipient hadn't allowed this realm
	limited    uint64 // refused: over a rate limit
	full       uint64 // refused: the recipient's inbox was full of unread notices
	tooMany    uint64 // refused: the recipient had too many unread notices from this realm
}

var (
	accounts = avl.NewTree() // address string -> *account
	senders  = avl.NewTree() // sender pkgpath -> *senderStats, only realms that called Post
	allowers = avl.NewTree() // sender pkgpath -> int, users who currently allow it

	lastNoticeID   uint64
	lastWatchID    uint64
	totalPosted    uint64
	totalRead      uint64
	totalDismissed uint64
	activeWatches  int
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
	var a *allowance
	if acc != nil {
		a = acc.findAllowance(from)
	}
	if a == nil {
		if v := senders.Get(from); v != nil {
			v.(*senderStats).notAllowed++
		}
		refuse(to, from, reasonNotAllowed)
		return 0, ErrNotAllowed
	}

	height := runtime.ChainHeight()
	stats := getSenderStats(from)
	// Each recipient has its own budget. There is no shared budget per
	// realm: one user with many wallets could use it up and silence the
	// realm for everyone else. What one inbox can receive is bounded by the
	// per-recipient window and the unread cap, and the signer pays storage.
	if !roomIn(&a.win, height, MaxPerRecipient) {
		stats.limited++
		refuse(to, from, reasonRateLimited)
		return 0, ErrRateLimited
	}
	if acc.unreadFrom(from) >= MaxUnreadPerSender {
		stats.tooMany++
		refuse(to, from, reasonTooMany)
		return 0, ErrTooManyUnread
	}
	if !acc.makeRoom() {
		stats.full++
		refuse(to, from, reasonInboxFull)
		return 0, ErrInboxFull
	}
	a.win.count++
	stats.sent++
	totalPosted++
	lastNoticeID++
	id := lastNoticeID

	acc.inbox = append(acc.inbox, pack(notice{id: id, from: from, kind: kind, title: title, link: link, height: height}))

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
	allowers.Set(sender, allowedBy(sender)+1)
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
			if n := allowedBy(sender); n > 1 {
				allowers.Set(sender, n-1)
			} else if n == 1 {
				allowers.Remove(sender)
			}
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
	i := -1
	if acc != nil {
		i = acc.indexOf(id)
	}
	if i < 0 {
		panic("bellcote: notice not found in your inbox")
	}
	acc.markRead(user, i)
}

// AckAll marks every unread notice in your inbox as read, and returns how
// many it marked.
func AckAll(cur realm) int {
	user := mustUser(cur)
	acc := findAccount(user)
	if acc == nil {
		return 0
	}
	marked := 0
	for i := range acc.inbox {
		if acc.markRead(user, i) {
			marked++
		}
	}
	return marked
}

// Dismiss removes one notice from your inbox. Removing it frees its storage,
// and the chain refunds that storage deposit to you. Dismissing an unread
// notice counts as reading it.
func Dismiss(cur realm, id uint64) {
	user := mustUser(cur)
	acc := findAccount(user)
	i := -1
	if acc != nil {
		i = acc.indexOf(id)
	}
	if i < 0 {
		panic("bellcote: notice not found in your inbox")
	}
	acc.markRead(user, i)
	n := unpack(acc.inbox[i])
	acc.removeAt(i)
	totalDismissed++
	chain.Emit("NoticeDismissed",
		"id", strconv.FormatUint(id, 10),
		"to", user.String(),
		"from", n.from,
	)
}

// ClearRead removes every notice you have read, refunding their storage
// deposits to you, and returns how many it removed.
func ClearRead(cur realm) int {
	user := mustUser(cur)
	acc := findAccount(user)
	if acc == nil {
		return 0
	}
	// A new slice, not a re-slice: re-slicing keeps the old backing array
	// stored, so nothing would be refunded.
	kept := make([]string, 0, len(acc.inbox))
	removed := 0
	for _, p := range acc.inbox {
		if isRead(p) {
			removed++
			continue
		}
		kept = append(kept, p)
	}
	if removed == 0 {
		return 0
	}
	acc.inbox = kept
	totalDismissed += uint64(removed)
	chain.Emit("NoticesCleared", "to", user.String(), "count", strconv.Itoa(removed))
	return removed
}

// ---- Watches (called by users) ----

// AddWatch asks to be told when pkgPath emits eventType. If attrKey is set,
// only events whose attrKey attribute equals your address match.
func AddWatch(cur realm, pkgPath, eventType, attrKey string) uint64 {
	user := mustUser(cur)
	if !validWatchPath(pkgPath) {
		panic("bellcote: pkgPath must be a realm or package path like gno.land/r/... or gno.land/p/...")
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

// LinkChannel records sha256(code + ":" + your address), in hex, for a secret
// one-time code from the Bellcote bot. The relay matches it to the chat that
// asked for the code, and only for the address that signed. The chat ID
// itself never goes on chain.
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
	i := acc.indexOf(id)
	if i < 0 {
		return Notice{}, false
	}
	return unpack(acc.inbox[i]).export(user), true
}

// UnreadCount returns how many stored notices user has not acknowledged.
func UnreadCount(user address) int {
	acc := findAccount(user)
	if acc == nil {
		return 0
	}
	count := 0
	for _, p := range acc.inbox {
		if !isRead(p) {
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

// Dismissed returns how many notices readers have dismissed or cleared.
func Dismissed() uint64 { return totalDismissed }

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

// indexOf returns the position of notice id in the inbox, or -1.
func (acc *account) indexOf(id uint64) int {
	prefix := strconv.FormatUint(id, 10) + sep
	for i, p := range acc.inbox {
		if strings.HasPrefix(p, prefix) {
			return i
		}
	}
	return -1
}

// markRead marks the notice at i as read, once, crediting its sender.
func (acc *account) markRead(user address, i int) bool {
	n := unpack(acc.inbox[i])
	if n.read {
		return false
	}
	n.read = true
	acc.inbox[i] = pack(n)
	totalRead++
	if v := senders.Get(n.from); v != nil {
		v.(*senderStats).delivered++
	}
	chain.Emit("NoticeRead",
		"id", strconv.FormatUint(n.id, 10),
		"to", user.String(),
		"from", n.from,
	)
	return true
}

// removeAt drops the notice at i into a new slice, so its storage is freed.
func (acc *account) removeAt(i int) {
	kept := make([]string, 0, len(acc.inbox)-1)
	kept = append(kept, acc.inbox[:i]...)
	kept = append(kept, acc.inbox[i+1:]...)
	acc.inbox = kept
}

// unreadFrom counts the unread notices sender has in this inbox.
func (acc *account) unreadFrom(sender string) int {
	n := 0
	for _, p := range acc.inbox {
		if !isRead(p) && strings.SplitN(p, sep, 5)[3] == sender {
			n++
		}
	}
	return n
}

// makeRoom reports whether a new notice fits. A full inbox drops its oldest
// read notice; one full of unread notices has no room.
func (acc *account) makeRoom() bool {
	if len(acc.inbox) < InboxSize {
		return true
	}
	for i, p := range acc.inbox {
		if isRead(p) {
			acc.removeAt(i)
			return true
		}
	}
	return false
}

// newestFirst calls fn for each stored notice, newest first.
func (acc *account) newestFirst(fn func(n notice)) {
	for i := len(acc.inbox) - 1; i >= 0; i-- {
		fn(unpack(acc.inbox[i]))
	}
}

// sep separates a packed notice's fields. Nothing stored can contain it:
// titles refuse control characters, and kinds, paths and links are checked.
const sep = "\x1f"

// pack stores a notice as one string: id, height, read, from, kind, title,
// link. A string costs a fraction of the storage of a struct with seven
// fields.
func pack(n notice) string {
	read := "0"
	if n.read {
		read = "1"
	}
	return strconv.FormatUint(n.id, 10) + sep + strconv.FormatInt(n.height, 10) + sep + read + sep +
		n.from + sep + n.kind + sep + n.title + sep + n.link
}

func unpack(p string) notice {
	f := strings.SplitN(p, sep, 7)
	if len(f) != 7 {
		panic("bellcote: corrupt notice")
	}
	id, _ := strconv.ParseUint(f[0], 10, 64)
	height, _ := strconv.ParseInt(f[1], 10, 64)
	return notice{id: id, height: height, read: f[2] == "1", from: f[3], kind: f[4], title: f[5], link: f[6]}
}

func isRead(p string) bool {
	f := strings.SplitN(p, sep, 4)
	return len(f) > 2 && f[2] == "1"
}

// refuse records why a notice didn't go out.
func refuse(to address, from, reason string) {
	chain.Emit("NoticeRefused", "to", to.String(), "from", from, "reason", reason)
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

// allowedBy counts the users who currently allow sender.
func allowedBy(sender string) int {
	if v := allowers.Get(sender); v != nil {
		return v.(int)
	}
	return 0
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
	for _, c := range s {
		if c < 0x20 || c == 0x7f {
			return false
		}
	}
	return true
}

func validLink(s string) bool {
	if s == "" {
		return true
	}
	// Characters that could break out of a markdown link or an HTML attribute.
	if len(s) > MaxLinkLen || strings.ContainsAny(s, " \n\r\t\"'<>`()[]\\") {
		return false
	}
	// No control characters at all: a link is shown in chats and pages.
	for _, c := range s {
		if c < 0x20 || c == 0x7f {
			return false
		}
	}
	return strings.HasPrefix(s, "https://") || (strings.HasPrefix(s, "/") && !strings.HasPrefix(s, "//"))
}

func validRealmPath(s string) bool {
	if len(s) > MaxPathLen || !strings.HasPrefix(s, "gno.land/r/") || len(s) <= len("gno.land/r/") {
		return false
	}
	return validPathChars(s[len("gno.land/"):])
}

// validPathChars accepts only what a package path can hold after
// "gno.land/": lowercase letters, digits, _, -, . and single slashes.
// Anything else could break out of a markdown link where paths are shown.
func validPathChars(s string) bool {
	if s == "" || s[0] == '/' || s[len(s)-1] == '/' || strings.Contains(s, "//") {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '_' && c != '/' && c != '-' && c != '.' {
			return false
		}
	}
	return true
}

// validWatchPath accepts realms and shared packages: events emitted inside a
// package such as gno.land/p/nt/grc20/v0 carry the package's path.
func validWatchPath(s string) bool {
	if validRealmPath(s) {
		return true
	}
	if len(s) > MaxPathLen || !strings.HasPrefix(s, "gno.land/p/") || len(s) <= len("gno.land/p/") {
		return false
	}
	return validPathChars(s[len("gno.land/"):])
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
