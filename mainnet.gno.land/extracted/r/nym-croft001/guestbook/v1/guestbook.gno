// Package guestbook is a stateful Croft widget realm implementing a visitor
// guestbook with storage-deposit-fair moderation:
//   - Signers retract their own entries and receive the storage-deposit refund.
//   - Owners hide unwanted entries without deleting them (no refund taken).
//   - Owners may purge hidden entries only after PurgeDelayBlocks.
//
// Guestbook never imports the host realm (zero import cycles); state is keyed
// directly by page owner address.
package guestbook

import (
	"chain/runtime"
	"errors"
	"strconv"
	"strings"
	"time"

	"gno.land/p/moul/txlink/v0"
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-croft001/croftkit/v1"
)

const (
	realmPath        = "gno.land/r/nym-croft001/guestbook/v1"
	MaxMsgBytes      = 280
	MinCfgMaxBytes   = 50
	RateLimitBlocks  = 17280     // ~1 day at ~5s/block
	PurgeDelayBlocks = 17280 * 7 // ~7 days after hiding
	MaxRenderEntries = 10
)

// Entry is a single guestbook signature.
type Entry struct {
	Seq       uint64
	Signer    address
	Msg       string
	Height    int64
	CreatedAt int64
	Hidden    bool
	HiddenAt  int64
}

type book struct {
	nextSeq  uint64
	entries  avl.Tree // zero-padded seq -> *Entry
	lastSign avl.Tree // signer address string -> int64 height
}

var (
	books         avl.Tree // owner address string -> *book
	totalSigns    int
	uniqueSigners avl.Tree // signer address string -> bool
)

// Stats returns aggregate non-owner guestbook interaction counts.
func Stats() (signs int, signers int) {
	return totalSigns, uniqueSigners.Size()
}

// Sign appends a message to owner's default guestbook (pageID == "").
func Sign(cur realm, owner address, msg string) {
	signPage(cur, owner, "", msg)
}

// SignPage appends a message to a specific page's guestbook scoped by (owner, pageID).
// Caller must be a user EOA, cannot be the owner, and is rate-limited to
// one signature per page per RateLimitBlocks.
func SignPage(cur realm, owner address, pageID, msg string) {
	signPage(cur, owner, pageID, msg)
}

func signPage(cur realm, owner address, pageID, msg string) {
	signer := requireUserCaller(cur)
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if signer == owner {
		panic("owner cannot sign their own guestbook")
	}
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}

	m := strings.TrimSpace(msg)
	if m == "" {
		panic("message cannot be empty")
	}
	if len(m) > MaxMsgBytes {
		panic("message exceeds max size of " + strconv.Itoa(MaxMsgBytes) + " bytes")
	}
	if err := croftkit.CheckPrintableMultiline(strings.ReplaceAll(m, "\r\n", "\n")); err != nil {
		panic("invalid message: " + err.Error())
	}

	b := getOrCreateBook(owner, pageID)
	now := runtime.ChainHeight()
	if prev := b.lastSign.Get(signer.String()); prev != nil {
		if now-prev.(int64) < RateLimitBlocks {
			panic("rate limited: wait before signing this guestbook again")
		}
	}

	b.nextSeq++
	seq := b.nextSeq
	b.entries.Set(seqKey(seq), &Entry{
		Seq:    seq,
		Signer: signer,
		Msg:    m,
		Height:    now,
		CreatedAt: time.Now().Unix(),
	})
	b.lastSign.Set(signer.String(), now)
	totalSigns++
	uniqueSigners.Set(signer.String(), true)
}

// Retract deletes the caller's own entry from owner's default guestbook.
// Deleting frees storage so the signer receives the storage-deposit refund.
func Retract(cur realm, owner address, seq uint64) {
	retractPage(cur, owner, "", seq)
}

// RetractPage deletes the caller's own entry from a page-scoped guestbook.
func RetractPage(cur realm, owner address, pageID string, seq uint64) {
	retractPage(cur, owner, pageID, seq)
}

func retractPage(cur realm, owner address, pageID string, seq uint64) {
	caller := requireUserCaller(cur)
	b := getBook(owner, pageID)
	if b == nil {
		panic("guestbook not found")
	}
	key := seqKey(seq)
	raw := b.entries.Get(key)
	if raw == nil {
		panic("entry not found")
	}
	entry := raw.(*Entry)
	if entry.Signer != caller {
		panic("only the original signer can retract an entry")
	}
	b.entries.Remove(key)
}

// Hide flags or unflags an entry on the caller's default guestbook without
// deleting it (preserving the signer's storage deposit).
func Hide(cur realm, seq uint64, hidden bool) {
	hidePage(cur, "", seq, hidden)
}

// HidePage flags or unflags an entry on a specific page's guestbook owned by caller.
func HidePage(cur realm, pageID string, seq uint64, hidden bool) {
	hidePage(cur, pageID, seq, hidden)
}

func hidePage(cur realm, pageID string, seq uint64, hidden bool) {
	owner := requireUserCaller(cur)
	b := getBook(owner, pageID)
	if b == nil {
		panic("guestbook not found")
	}
	raw := b.entries.Get(seqKey(seq))
	if raw == nil {
		panic("entry not found")
	}
	entry := raw.(*Entry)
	entry.Hidden = hidden
	if hidden {
		if entry.HiddenAt == 0 {
			entry.HiddenAt = runtime.ChainHeight()
		}
	} else {
		entry.HiddenAt = 0
	}
}

// Purge deletes a hidden entry on the caller's default guestbook once at least
// PurgeDelayBlocks have elapsed since it was hidden.
func Purge(cur realm, seq uint64) {
	purgePage(cur, "", seq)
}

// PurgePage deletes a hidden entry on a specific page's guestbook once PurgeDelayBlocks have elapsed.
func PurgePage(cur realm, pageID string, seq uint64) {
	purgePage(cur, pageID, seq)
}

func purgePage(cur realm, pageID string, seq uint64) {
	owner := requireUserCaller(cur)
	b := getBook(owner, pageID)
	if b == nil {
		panic("guestbook not found")
	}
	key := seqKey(seq)
	raw := b.entries.Get(key)
	if raw == nil {
		panic("entry not found")
	}
	entry := raw.(*Entry)
	if !entry.Hidden {
		panic("entry must be hidden before it can be purged")
	}
	if runtime.ChainHeight()-entry.HiddenAt < PurgeDelayBlocks {
		panic("purge delay has not elapsed yet")
	}
	b.entries.Remove(key)
}

// EntryCount returns the total number of stored entries (visible + hidden)
// for owner's default guestbook.
func EntryCount(owner address) int {
	return EntryCountPage(owner, "")
}

// EntryCountPage returns the total number of stored entries for (owner, pageID).
func EntryCountPage(owner address, pageID string) int {
	b := getBook(owner, pageID)
	if b == nil {
		return 0
	}
	return b.entries.Size()
}

// Render renders a standalone view of owner's guestbook at /r/.../guestbook/v0:<owner>[/<pageID>].
func Render(path string) string {
	p := strings.TrimSpace(path)
	if p == "" {
		return "# Croft Guestbook\n\nVisit a Croft page or pass `:<owner_address>` to view a guestbook."
	}
	ownerStr := p
	pageID := ""
	if idx := strings.IndexByte(p, '/'); idx >= 0 {
		ownerStr = p[:idx]
		pageID = p[idx+1:]
	}
	owner := address(ownerStr)
	if !owner.IsValid() {
		return "# Invalid address\n\n`" + croftkit.SanitizeInline(p) + "` is not a valid Gno address."
	}
	return (adapter{}).Render(croftkit.RenderCtx{Owner: owner, PageID: pageID})
}

// Widget returns the croftkit.Widget adapter for registration in the host realm
// or in Mode B standalone realms.
func Widget() croftkit.Widget {
	return adapter{}
}

type adapter struct{}

func (adapter) Kind() string { return "guestbook" }

func (adapter) Describe() string {
	return "Visitor guestbook with Retract/Hide/Purge (optional cfg: max=50..280)"
}

func (adapter) ValidateCfg(cfg string) error {
	_, err := parseMaxCfg(cfg)
	return err
}

func (adapter) Render(ctx croftkit.RenderCtx) string {
	maxLen, err := parseMaxCfg(ctx.Cfg)
	if err != nil {
		maxLen = MaxMsgBytes
	}

	var sb strings.Builder
	sb.WriteString("### Guestbook\n\n")

	var signURL string
	if strings.TrimSpace(ctx.PageID) == "" {
		signURL = txlink.Realm(realmPath).NewLink("Sign").
			AddArgs("owner", ctx.Owner.String()).
			URL()
	} else {
		signURL = txlink.Realm(realmPath).NewLink("SignPage").
			AddArgs("owner", ctx.Owner.String(), "pageID", strings.TrimSpace(ctx.PageID)).
			URL()
	}
	sb.WriteString(`<gno-button href="`)
	sb.WriteString(signURL)
	sb.WriteString(`" label="` + croftkit.EmojiPrefix(ctx, "✍️") + `Sign the guestbook" variant="` + croftkit.AccentButtonVariant(ctx.ButtonStyle, ctx.Accent) + `" />`)
	sb.WriteString("\n\n")

	b := getBook(ctx.Owner, ctx.PageID)
	if b == nil || b.entries.Size() == 0 {
		sb.WriteString("_No signatures yet — be the first to sign!_\n")
		return sb.String()
	}

	const maxRenderScan = 200
	shown := 0
	scanned := 0
	b.entries.ReverseIterate("", "", func(_ string, val any) bool {
		if shown >= MaxRenderEntries || scanned >= maxRenderScan {
			return true
		}
		scanned++
		e := val.(*Entry)
		if e.Hidden {
			return false
		}
		shown++
		msg := croftkit.EnforceBudget(e.Msg, maxLen)
		signerLabel := shortAddr(e.Signer)
		signerAv := ""
		if ctx.LookupProfile != nil {
			dn, av := ctx.LookupProfile(e.Signer)
			if dn != "" {
				signerLabel = croftkit.SanitizeInline(dn)
			}
			signerAv = av
		}
		sb.WriteString("- ")
		if signerAv != "" {
			sb.WriteString("[![" + signerLabel + "](" + croftkit.SmallAvatarURL(signerAv) + ")](" + ctx.PagePath + ") ")
		}
		sb.WriteString("**")
		sb.WriteString(signerLabel)
		sb.WriteString("** _(")
		sb.WriteString(formatTimestamp(e.CreatedAt))
		sb.WriteString(")_: ")
		sb.WriteString(croftkit.SanitizeBlock(msg))
		sb.WriteByte('\n')
		return false
	})

	if shown == 0 {
		sb.WriteString("_No visible signatures yet._\n")
	}
	return sb.String()
}

// --- Internal helpers ---

func requireUserCaller(cur realm) address {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("user EOA call required; realm callers are rejected")
	}
	return caller.Address()
}

func getBook(owner address, pageID string) *book {
	v := books.Get(croftkit.ScopeKey(owner, pageID))
	if v == nil {
		return nil
	}
	return v.(*book)
}

func getOrCreateBook(owner address, pageID string) *book {
	if b := getBook(owner, pageID); b != nil {
		return b
	}
	b := &book{}
	books.Set(croftkit.ScopeKey(owner, pageID), b)
	return b
}

func seqKey(seq uint64) string {
	s := strconv.FormatUint(seq, 10)
	if len(s) >= 16 {
		return s
	}
	return strings.Repeat("0", 16-len(s)) + s
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func parseMaxCfg(cfg string) (int, error) {
	trimmed := strings.TrimSpace(cfg)
	if trimmed == "" {
		return MaxMsgBytes, nil
	}
	if !strings.HasPrefix(trimmed, "max=") {
		return 0, errors.New("guestbook config must be empty or 'max=<50..280>'")
	}
	n, err := strconv.Atoi(strings.TrimPrefix(trimmed, "max="))
	if err != nil || n < MinCfgMaxBytes || n > MaxMsgBytes {
		return 0, errors.New("guestbook max must be between " + strconv.Itoa(MinCfgMaxBytes) + " and " + strconv.Itoa(MaxMsgBytes))
	}
	return n, nil
}

func formatTimestamp(unixSec int64) string {
	if unixSec <= 0 {
		return "On-chain"
	}
	return time.Unix(unixSec, 0).UTC().Format("Jan 2, 2006 · 15:04 UTC")
}
