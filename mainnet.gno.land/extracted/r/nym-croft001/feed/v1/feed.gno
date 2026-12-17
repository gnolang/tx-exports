// Package feed is a stateful Croft widget realm for X-style Timelines and
// multi-member Community Feeds with on-chain ❤️ Likes and 💬 Replies.
//
// Each feed is scoped to (owner, pageID). Keeps up to 50 posts per page
// (older posts are pruned automatically so their storage deposit is refunded).
// In Community Mode, the page owner controls membership (admin allowlist or
// open posting) and all member posts render in one unified X-style stream.
//
// Feed never imports the host realm (zero import cycles).
package feed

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
	realmPath         = "gno.land/r/nym-croft001/feed/v1"
	MaxPostBytes      = 280
	MaxReplyBytes     = 200
	MaxPostsPerOwner  = 50
	MaxRepliesPerPost        = 20
	MaxRepliesPerUserPerPost = 3
	MaxRenderPosts    = 5
	MaxRenderReplies  = 3
	EditWindowSeconds = 15 * 60 // 15 minutes
)

// ReplyItem is a short on-chain comment on a timeline post.
type ReplyItem struct {
	ID        uint64
	Author    address
	Msg       string
	CreatedAt int64
}

// PostItem is a single status post on a timeline or community feed.
type PostItem struct {
	Seq          uint64
	Author       address
	Text         string
	Height       int64
	CreatedAt    int64       // block Unix timestamp (seconds)
	Edited       bool        // true once edited within EditWindowSeconds
	Likes        avl.Tree    // liker address string -> true (1 like per address)
	Replies      []ReplyItem // capped at MaxRepliesPerPost
	nextReplySeq uint64
}

type userFeed struct {
	nextSeq       uint64
	posts         avl.Tree // zero-padded seq -> *PostItem
	communityMode bool
	openPosting   bool
	members       avl.Tree // approved member address string -> true
}

var (
	feeds          avl.Tree // croftkit.ScopeKey(owner, pageID) -> *userFeed
	totalPosts     int
	totalLikes     int
	totalReplies   int
	uniqueEngagers avl.Tree // address string -> bool
)

// Stats returns the aggregate number of feed posts published.
func Stats() int {
	return totalPosts
}

// EngagementStats returns aggregate on-chain likes, replies, and unique engagers.
func EngagementStats() (likes int, replies int, engagers int) {
	return totalLikes, totalReplies, uniqueEngagers.Size()
}

const croftHostPkgPath = "gno.land/r/nym-croft001/croft/v1"

// EnableCommunityFromHost automatically enables Community Feed mode (admin-curated
// member updates; owner + approved members can post, everyone can like & reply)
// whenever the Croft host realm creates or updates a Community page.
func EnableCommunityFromHost(cur realm, owner address, pageID string) {
	if cur.Previous().PkgPath() != croftHostPkgPath {
		panic("unauthorized: EnableCommunityFromHost may only be called by croft host realm")
	}
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	f := getOrCreateFeed(owner, pageID)
	f.communityMode = true
}

// AddMemberFromHost grants posting rights on owner's community feed (callable only by croft host realm).
func AddMemberFromHost(cur realm, owner address, pageID string, member address) {
	if cur.Previous().PkgPath() != croftHostPkgPath {
		panic("unauthorized: AddMemberFromHost may only be called by croft host realm")
	}
	if !owner.IsValid() || !member.IsValid() {
		panic("invalid owner or member address")
	}
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	f := getOrCreateFeed(owner, pageID)
	f.communityMode = true
	f.members.Set(member.String(), true)
}

// RemoveMemberFromHost revokes posting rights on owner's community feed (callable only by croft host realm).
func RemoveMemberFromHost(cur realm, owner address, pageID string, member address) {
	if cur.Previous().PkgPath() != croftHostPkgPath {
		panic("unauthorized: RemoveMemberFromHost may only be called by croft host realm")
	}
	f := getFeed(owner, pageID)
	if f == nil {
		return
	}
	f.members.Remove(member.String())
}

// SetCommunityMode enables or disables multi-member Community Feed mode on the
// caller's pageID. When openPosting is false, only the owner and AddMember-approved
// addresses may post; when true, any user EOA may post.
func SetCommunityMode(cur realm, pageID string, enabled, openPosting bool) {
	owner := requireUserCaller(cur)
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	f := getOrCreateFeed(owner, pageID)
	f.communityMode = enabled
	f.openPosting = openPosting
}

// AddMember grants posting rights on the caller's community feed (owner-only).
func AddMember(cur realm, pageID string, member address) {
	owner := requireUserCaller(cur)
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	if !member.IsValid() {
		panic("invalid member address")
	}
	f := getOrCreateFeed(owner, pageID)
	f.members.Set(member.String(), true)
}

// RemoveMember revokes posting rights on the caller's community feed (owner-only).
func RemoveMember(cur realm, pageID string, member address) {
	owner := requireUserCaller(cur)
	f := getFeed(owner, pageID)
	if f == nil {
		return
	}
	f.members.Remove(member.String())
}

// Post publishes a short status update to the caller's default timeline (pageID == "").
func Post(cur realm, text string) {
	postInternal(cur, requireUserCaller(cur), "", text, false)
}

// PostPage publishes a short status update to the caller's page-scoped timeline.
func PostPage(cur realm, pageID, text string) {
	postInternal(cur, requireUserCaller(cur), pageID, text, false)
}

// PostForOwner publishes a status update on (owner, pageID)'s timeline.
// Rejects any non-owner caller outright in simulation (0 gas spent).
func PostForOwner(cur realm, owner address, pageID, text string) {
	caller := requireUserCaller(cur)
	if caller != owner {
		panic("unauthorized: only the page owner can post to this timeline")
	}
	postInternal(cur, caller, pageID, text, false)
}

// PostAsMember publishes a post to (owner, pageID)'s Community Feed.
// Requires Community Mode enabled and caller to be owner, an approved member,
// or any user when openPosting is enabled.
func PostAsMember(cur realm, owner address, pageID, text string) {
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	postInternal(cur, owner, pageID, text, true)
}

func postInternal(cur realm, owner address, pageID, text string, memberPost bool) {
	author := requireUserCaller(cur)
	if err := croftkit.ValidatePageID(pageID); err != nil {
		panic("invalid pageID: " + err.Error())
	}
	if memberPost {
		f := getFeed(owner, pageID)
		if f == nil || !f.communityMode {
			panic("community feed is not enabled for this page")
		}
		if author != owner && !f.openPosting && !f.members.Has(author.String()) {
			panic("unauthorized: caller is not an approved community member")
		}
	}

	t := strings.TrimSpace(text)
	if t == "" {
		panic("post cannot be empty")
	}
	if len(t) > MaxPostBytes {
		panic("post exceeds max size of " + strconv.Itoa(MaxPostBytes) + " bytes")
	}
	if err := croftkit.CheckPrintableMultiline(strings.ReplaceAll(t, "\r\n", "\n")); err != nil {
		panic("invalid post: " + err.Error())
	}

	f := getOrCreateFeed(owner, pageID)
	f.nextSeq++
	f.posts.Set(seqKey(f.nextSeq), &PostItem{
		Seq:       f.nextSeq,
		Author:    author,
		Text:      t,
		Height:    runtime.ChainHeight(),
		CreatedAt: time.Now().Unix(),
	})
	totalPosts++
	if author != owner {
		uniqueEngagers.Set(author.String(), true)
	}

	// Prune oldest posts beyond MaxPostsPerOwner.
	for f.posts.Size() > MaxPostsPerOwner {
		oldestKey, _ := f.posts.GetByIndex(0)
		f.posts.Remove(oldestKey)
	}
}

// Like adds a single on-chain ❤️ reaction (1 per address per post).
// EditPost updates a post's text. Only the original author may edit, and only
// within 15 minutes (EditWindowSeconds) of when the post was created.
func EditPost(cur realm, owner address, pageID string, seq uint64, text string) {
	caller := requireUserCaller(cur)
	p := getPost(owner, pageID, seq)
	if p == nil {
		panic("post not found")
	}
	if caller != p.Author {
		panic("unauthorized: only the post author can edit this post")
	}
	if time.Now().Unix()-p.CreatedAt > EditWindowSeconds {
		panic("edit window expired: posts can only be edited within 15 minutes of posting")
	}
	t := strings.TrimSpace(text)
	if t == "" {
		panic("post text cannot be empty")
	}
	if len(t) > MaxPostBytes {
		panic("post exceeds max size of " + strconv.Itoa(MaxPostBytes) + " bytes")
	}
	norm := strings.ReplaceAll(t, "\r\n", "\n")
	if err := croftkit.CheckPrintableMultiline(norm); err != nil {
		panic("invalid post: " + err.Error())
	}
	p.Text = norm
	p.Edited = true
}

// DeletePost permanently removes a post from (owner, pageID), freeing its on-chain
// state. Callable by the post author or the page owner.
func DeletePost(cur realm, owner address, pageID string, seq uint64) {
	caller := requireUserCaller(cur)
	f := getFeed(owner, pageID)
	if f == nil {
		panic("post not found")
	}
	p := getPost(owner, pageID, seq)
	if p == nil {
		panic("post not found")
	}
	key := seqKey(seq)
	if caller != p.Author && caller != owner {
		panic("unauthorized: only the post author or page owner can delete this post")
	}
	f.posts.Remove(key)
}

func Like(cur realm, owner address, pageID string, seq uint64) {
	liker := requireUserCaller(cur)
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	p := getPost(owner, pageID, seq)
	if p == nil {
		panic("post not found")
	}
	if p.Likes.Has(liker.String()) {
		panic("address has already liked this post")
	}
	p.Likes.Set(liker.String(), true)
	totalLikes++
	uniqueEngagers.Set(liker.String(), true)
}

// Reply appends a short on-chain comment (<= 200 bytes) to a post.
func Reply(cur realm, owner address, pageID string, seq uint64, msg string) {
	author := requireUserCaller(cur)
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	p := getPost(owner, pageID, seq)
	if p == nil {
		panic("post not found")
	}
	if len(p.Replies) >= MaxRepliesPerPost {
		panic("post has reached max replies (" + strconv.Itoa(MaxRepliesPerPost) + ")")
	}
	userReplies := 0
	for _, r := range p.Replies {
		if r.Author == author {
			userReplies++
		}
	}
	if userReplies >= MaxRepliesPerUserPerPost {
		panic("caller has reached max replies per post (" + strconv.Itoa(MaxRepliesPerUserPerPost) + ")")
	}
	m := strings.TrimSpace(msg)
	if m == "" {
		panic("reply cannot be empty")
	}
	if len(m) > MaxReplyBytes {
		panic("reply exceeds max size of " + strconv.Itoa(MaxReplyBytes) + " bytes")
	}
	if err := croftkit.CheckPrintableSingleLine(m); err != nil {
		panic("invalid reply: " + err.Error())
	}
	rid := p.nextReplySeq
	p.nextReplySeq++
	p.Replies = append(p.Replies, ReplyItem{
		ID:        rid,
		Author:    author,
		Msg:       m,
		CreatedAt: time.Now().Unix(),
	})
	totalReplies++
	uniqueEngagers.Set(author.String(), true)
}

// DeleteReply removes a reply by its stable replyID (R-06). Callable by the reply author or page owner.
func DeleteReply(cur realm, owner address, pageID string, seq uint64, replyID uint64) {
	caller := requireUserCaller(cur)
	p := getPost(owner, pageID, seq)
	if p == nil {
		panic("post not found")
	}
	idx := -1
	for i := range p.Replies {
		if p.Replies[i].ID == replyID {
			idx = i
			break
		}
	}
	if idx < 0 {
		panic("reply not found")
	}
	if caller != p.Replies[idx].Author && caller != owner {
		panic("unauthorized: only the reply author or page owner can delete this reply")
	}
	p.Replies = append(p.Replies[:idx], p.Replies[idx+1:]...)
}

// PostCount returns the number of stored posts for owner's default timeline.
func PostCount(owner address) int {
	return PostCountPage(owner, "")
}

// PostCountPage returns the number of stored posts for (owner, pageID).
func PostCountPage(owner address, pageID string) int {
	f := getFeed(owner, pageID)
	if f == nil {
		return 0
	}
	return f.posts.Size()
}

// Render renders a standalone view of owner's feed at /r/.../feed/v0:<owner>[/<pageID>].
func Render(path string) string {
	p := strings.TrimSpace(path)
	if p == "" {
		return "# Croft Updates\n\nOn-chain status updates & community feeds. Pass `:<owner_address>` to view."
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

func (adapter) Kind() string { return "feed" }

func (adapter) Describe() string {
	return "On-chain status updates & community feed with ❤️ Likes and 💬 Replies"
}

func (adapter) ValidateCfg(cfg string) error {
	if strings.TrimSpace(cfg) != "" {
		return errors.New("feed widget takes no configuration")
	}
	return nil
}

func (adapter) Render(ctx croftkit.RenderCtx) string {
	pid := strings.TrimSpace(ctx.PageID)
	f := getFeed(ctx.Owner, pid)
	isCommunity := (f != nil && f.communityMode) || ctx.PageType == croftkit.PageTypeCommunity
	btnVariant := croftkit.AccentButtonVariant(ctx.ButtonStyle, ctx.Accent)

	var sb strings.Builder
	if isCommunity {
		sb.WriteString("### Member updates\n\n")
		postURL := txlink.Realm(realmPath).NewLink("PostAsMember").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid).
			URL()
		addMemberURL := txlink.Realm(croftHostPkgPath).NewLink("AddCommunityMember").
			AddArgs("handle", pid).
			URL()
		sb.WriteString(`<gno-button href="`)
		sb.WriteString(postURL)
		sb.WriteString(`" label="` + croftkit.EmojiPrefix(ctx, "✍️") + `Post member update" variant="`)
		sb.WriteString(btnVariant)
		sb.WriteString(`" /> `)
		sb.WriteString(`<gno-button href="`)
		sb.WriteString(addMemberURL)
		sb.WriteString(`" label="+ Add member" variant="outline" />`)
		sb.WriteString(" _Member updates · non-members can " + croftkit.EmojiPrefix(ctx, "❤️") + "like & " + croftkit.EmojiPrefix(ctx, "💬") + "reply below._\n\n")
	} else {
		sb.WriteString("### Updates\n\n")
		postURL := txlink.Realm(realmPath).NewLink("PostForOwner").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid).
			URL()
		sb.WriteString(`<gno-button href="`)
		sb.WriteString(postURL)
		sb.WriteString(`" label="` + croftkit.EmojiPrefix(ctx, "✍️") + `Post update" variant="`)
		sb.WriteString(btnVariant)
		sb.WriteString(`" />`)
		sb.WriteString(" _Owner updates · visitors can " + croftkit.EmojiPrefix(ctx, "❤️") + "like & " + croftkit.EmojiPrefix(ctx, "💬") + "reply below._\n\n")
	}

	if f == nil || f.posts.Size() == 0 {
		sb.WriteString("_No updates posted yet._\n")
		return sb.String()
	}

	shown := 0
	f.posts.ReverseIterate("", "", func(_ string, val any) bool {
		if shown >= MaxRenderPosts {
			return true
		}
		p := val.(*PostItem)
		shown++
		author, authorAv := resolveAuthor(ctx, p.Author)
		if author == "" {
			handle := strings.TrimSpace(ctx.Handle)
			if !isCommunity && p.Author == ctx.Owner && handle != "" && !strings.Contains(handle, "/") {
				author = croftkit.SanitizeInline(handle)
			} else {
				author = shortAddr(p.Author.String())
			}
		}
		ts := formatTimestamp(p.CreatedAt)
		if p.Edited {
			ts += " · edited"
		}
		seqStr := strconv.FormatUint(p.Seq, 10)
		canEdit := time.Now().Unix()-p.CreatedAt <= EditWindowSeconds

		likeURL := txlink.Realm(realmPath).NewLink("Like").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid, "seq", seqStr).
			URL()
		replyURL := txlink.Realm(realmPath).NewLink("Reply").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid, "seq", seqStr).
			URL()
		editURL := txlink.Realm(realmPath).NewLink("EditPost").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid, "seq", seqStr).
			URL()
		deleteURL := txlink.Realm(realmPath).NewLink("DeletePost").
			AddArgs("owner", ctx.Owner.String(), "pageID", pid, "seq", seqStr).
			URL()

		actionBtns := func() string {
			likeLbl := "Like "
			replyLbl := "Reply "
			if croftkit.ShowWidgetEmojis(ctx) {
				likeLbl = "❤️ "
				replyLbl = "💬 "
			}
			btns := `<gno-button href="` + likeURL + `" label="` + likeLbl + strconv.Itoa(p.Likes.Size()) + `" variant="outline" /> ` +
				`<gno-button href="` + replyURL + `" label="` + replyLbl + strconv.Itoa(len(p.Replies)) + `" variant="outline" />`
			if canEdit {
				btns += ` <gno-button href="` + editURL + `" label="Edit" variant="outline" />`
			}
			btns += ` <gno-button href="` + deleteURL + `" label="Delete" variant="outline" />`
			return btns
		}

		if ctx.CardStyle == croftkit.CardStyleCompact {
			sb.WriteString("**@")
			sb.WriteString(author)
			sb.WriteString("** — ")
			sb.WriteString(croftkit.SanitizeBlock(p.Text))
			sb.WriteString(" _(")
			sb.WriteString(ts)
			sb.WriteString(")_ ")
			sb.WriteString(actionBtns())
			sb.WriteString("\n\n")
			return false
		}

		sb.WriteString("<gno-frame>\n\n")
		if authorAv != "" {
			sb.WriteString("[![" + author + "](" + croftkit.SmallAvatarURL(authorAv) + ")](" + ctx.PagePath + ") ")
		}
		sb.WriteString("**@")
		sb.WriteString(author)
		sb.WriteString("**\n\n")
		sb.WriteString(croftkit.SanitizeBlock(p.Text))
		sb.WriteString("\n\n_")
		sb.WriteString(ts)
		sb.WriteString("_  ")
		sb.WriteString(actionBtns())
		sb.WriteByte('\n')

		if len(p.Replies) > 0 {
			sb.WriteByte('\n')
			start := len(p.Replies) - MaxRenderReplies
			if start < 0 {
				start = 0
			}
			for i := start; i < len(p.Replies); i++ {
				rep := p.Replies[i]
				repName, repAv := resolveAuthor(ctx, rep.Author)
				if repName == "" {
					repName = shortAddr(rep.Author.String())
				}
				sb.WriteString("> - ")
				if repAv != "" {
					sb.WriteString("[![" + repName + "](" + croftkit.SmallAvatarURL(repAv) + ")](" + ctx.PagePath + ") ")
				}
				sb.WriteString("**@")
				sb.WriteString(repName)
				sb.WriteString("**: ")
				sb.WriteString(croftkit.SanitizeInline(rep.Msg))
				sb.WriteByte('\n')
			}
		}
		sb.WriteString("\n</gno-frame>\n\n")
		return false
	})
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

func getFeed(owner address, pageID string) *userFeed {
	v := feeds.Get(croftkit.ScopeKey(owner, pageID))
	if v == nil {
		return nil
	}
	return v.(*userFeed)
}

func getOrCreateFeed(owner address, pageID string) *userFeed {
	if f := getFeed(owner, pageID); f != nil {
		return f
	}
	f := &userFeed{}
	feeds.Set(croftkit.ScopeKey(owner, pageID), f)
	return f
}

func getPost(owner address, pageID string, seq uint64) *PostItem {
	f := getFeed(owner, pageID)
	if f == nil {
		return nil
	}
	v := f.posts.Get(seqKey(seq))
	if v == nil {
		return nil
	}
	return v.(*PostItem)
}

func seqKey(seq uint64) string {
	s := strconv.FormatUint(seq, 10)
	if len(s) >= 16 {
		return s
	}
	return strings.Repeat("0", 16-len(s)) + s
}

func shortAddr(s string) string {
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}

func formatTimestamp(unixSec int64) string {
	if unixSec <= 0 {
		return "On-chain"
	}
	return time.Unix(unixSec, 0).UTC().Format("Jan 2, 2006 · 15:04 UTC")
}

func resolveAuthor(ctx croftkit.RenderCtx, a address) (string, string) {
	if ctx.LookupProfile == nil {
		return "", ""
	}
	name, av := ctx.LookupProfile(a)
	if name != "" {
		name = croftkit.SanitizeInline(name)
	}
	return name, av
}
