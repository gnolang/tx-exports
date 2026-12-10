// Package commons is Fork Club's permanent store of posts.
//
// Anyone can append a post. The author is always the address that called
// Append, so no other realm can post in someone's name. Posts are never
// edited or deleted; an author can only mark a post retracted. There is no
// admin, pause or upgrade.
//
// A post belongs to a family: a conversation shared by every club lens
// descended from the same root. The commons does not interpret families or
// clubs; lens realms do.
package commons

import (
	"chain"
	"chain/markdown"
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// Version identifies this commons API.
const Version = "forkclub-commons/v1"

// Limits. Bodies are capped so a page of posts stays inside the per-query
// budget, and the rate cap bounds floods from a single address.
const (
	MaxBodyLen   = 4000
	MaxAnchorLen = 256
	MaxFamilyLen = 300 // room for a lens prefix such as "anchor:" plus a full anchor
	MaxClubLen   = 64
	MaxMetaLen   = 512
	MaxList      = 100

	// RateWindow and RateMax: at most RateMax posts per author per
	// RateWindow blocks (about 6 minutes at 3.5 seconds per block).
	RateWindow int64 = 100
	RateMax          = 10
)

// KeyChars are the characters allowed in a family, club or anchor: enough
// for package paths, URLs and IDs, and nothing that can break out of a
// link, a heading or an HTML attribute.
const KeyChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~/:@!$+,;=*#?&%"

var keyLo, keyHi = charMask(KeyChars)

// metaLo, metaHi allow printable ASCII including the space.
const metaLo, metaHi uint64 = 0xFFFFFFFF00000000, 0x7FFFFFFFFFFFFFFF

// Post is one entry in the commons.
type Post struct {
	ID         uint64
	Author     address
	Family     string // conversation key, e.g. "club:builders" or "anchor:gno.land/r/gov/dao:21"
	Club       string // club the post was written in, informational
	Anchor     string // what the post is about, optional
	Parent     uint64 // 0 for a thread's first post
	Root       uint64 // first post of the thread (itself for a root)
	Depth      int    // 0 for a root, parent's depth + 1 for a reply
	Body       string
	Meta       string // optional printable ASCII for future lenses, e.g. "kind=poll"
	Height     int64
	Time       int64 // unix seconds
	Replies    int   // direct replies
	ThreadSize int   // on a root: replies anywhere in the thread
	Retracted  bool

	replies *idList // direct replies, oldest first; nil until the first reply
	thread  *idList // on a root: every reply in the thread, oldest first; nil until the first reply
}

// Storage layout. Every insert into an AVL tree stores new tree nodes, so
// the commons keeps one tree entry per post, per family and per author,
// and records the rest as plain ID lists inside those entries.
type familyInfo struct {
	posts      int
	lastHeight int64
	activityAt string // current key in byActivity
	roots      idList // thread roots, oldest first
}

type authorInfo struct {
	firstSeen   int64
	windowStart int64
	windowCount int
	posts       idList // all posts, oldest first
}

var (
	ids seqid.ID

	posts      = avl.NewTree() // id -> *Post
	families   = avl.NewTree() // family -> *familyInfo
	authors    = avl.NewTree() // author -> *authorInfo
	byActivity = avl.NewTree() // inverted height \x00 family -> family
)

// Append adds a post and returns its ID. The caller is the author.
// parent is 0 for a new thread; a reply must stay in its parent's family.
func Append(cur realm, family, club, anchor string, parent uint64, body string) uint64 {
	return add(cur.Previous().Address(), family, club, anchor, parent, body, "")
}

// AppendMeta is Append with a metadata string for lenses that need more
// than text, such as "kind=poll". Up to MaxMetaLen bytes of printable ASCII.
func AppendMeta(cur realm, family, club, anchor string, parent uint64, body, meta string) uint64 {
	return add(cur.Previous().Address(), family, club, anchor, parent, body, meta)
}

func add(author address, family, club, anchor string, parent uint64, body, meta string) uint64 {
	if !ValidKey(family, MaxFamilyLen) {
		panic("invalid family: use 1-" + strconv.Itoa(MaxFamilyLen) + " characters from KeyChars")
	}
	if club != "" && !ValidKey(club, MaxClubLen) {
		panic("invalid club")
	}
	if anchor != "" && !ValidKey(anchor, MaxAnchorLen) {
		panic("invalid anchor")
	}
	if meta != "" && !markdown.MatchCharsetN(meta, metaLo, metaHi, metaLo, metaHi, 1, MaxMetaLen) {
		panic("invalid meta: printable ASCII, max " + strconv.Itoa(MaxMetaLen) + " bytes")
	}
	if len(body) > MaxBodyLen {
		panic("body is too long (max " + strconv.Itoa(MaxBodyLen) + " bytes)")
	}
	body = strings.TrimSpace(markdown.NormalizeBreaks(markdown.StripBidiAndZeroWidth(body)))
	if body == "" {
		panic("body is required")
	}

	height := runtime.ChainHeight()
	a := authorFor(author, height)
	checkRate(a, height)

	var pp, root *Post
	if parent != 0 {
		pp = mustGetPtr(parent)
		if pp.Family != family {
			panic("a reply must stay in its parent's family")
		}
		root = mustGetPtr(pp.Root)
		if anchor == "" {
			anchor = pp.Anchor
		}
	}

	id := uint64(ids.Next())
	p := &Post{
		ID:     id,
		Author: author,
		Family: family,
		Club:   club,
		Anchor: anchor,
		Parent: parent,
		Root:   id,
		Body:   body,
		Meta:   meta,
		Height: height,
		Time:   time.Now().Unix(),
	}
	if pp != nil {
		p.Root = root.ID
		p.Depth = pp.Depth + 1
		if pp.replies == nil {
			pp.replies = &idList{}
		}
		pp.replies.add(id)
		pp.Replies++
		if root.thread == nil {
			root.thread = &idList{}
		}
		root.thread.add(id)
		root.ThreadSize++
	}
	posts.Set(idKey(id), p)
	a.posts.add(id)
	touchFamily(family, id, parent == 0, height)

	chain.Emit("Post",
		"id", strconv.FormatUint(id, 10),
		"family", family,
		"club", club,
		"anchor", anchor,
		"parent", strconv.FormatUint(parent, 10),
		"root", strconv.FormatUint(p.Root, 10),
		"author", author.String(),
	)
	return id
}

// Retract marks the caller's own post as retracted. The text stays in the
// commons; lenses decide whether to fold or hide it.
func Retract(cur realm, id uint64) {
	p := mustGetPtr(id)
	if p.Author != cur.Previous().Address() {
		panic("only the author can retract a post")
	}
	if p.Retracted {
		return
	}
	p.Retracted = true
	chain.Emit("Retract", "id", strconv.FormatUint(id, 10), "author", p.Author.String())
}

// ValidKey reports whether s is a valid family, club or anchor of at most
// max bytes.
func ValidKey(s string, max int) bool {
	return markdown.MatchCharsetN(s, keyLo, keyHi, keyLo, keyHi, 1, max)
}

// Get returns a copy of the post with the given ID.
func Get(id uint64) (Post, bool) {
	v := posts.Get(idKey(id))
	if v == nil {
		return Post{}, false
	}
	return copyPost(v.(*Post)), true
}

// Count returns the number of posts in the commons.
func Count() int {
	return posts.Size()
}

// FirstSeen returns the block height of the author's first post, or 0.
func FirstSeen(author address) int64 {
	v := authors.Get(author.String())
	if v == nil {
		return 0
	}
	return v.(*authorInfo).firstSeen
}

// FamilyInfo returns how many posts and threads a family has, and the block
// of its latest post.
func FamilyInfo(family string) (posts, threads int, lastHeight int64) {
	v := families.Get(family)
	if v == nil {
		return 0, 0, 0
	}
	f := v.(*familyInfo)
	return f.posts, f.roots.n, f.lastHeight
}

// ActiveFamilies returns up to n families, most recently active first.
func ActiveFamilies(n int) []string {
	out, _ := ActiveFamiliesAfter("", n)
	return out
}

// ActiveFamiliesAfter pages through families by recent activity. Pass ""
// for the first page, then the returned cursor; an empty cursor means
// there is nothing more.
func ActiveFamiliesAfter(cursor string, n int) (families []string, next string) {
	n = clampList(n)
	families = []string{}
	start := ""
	if cursor != "" {
		start = cursor + "\x00"
	}
	last := ""
	more := false
	byActivity.Iterate(start, "", func(k string, v any) bool {
		if len(families) >= n {
			more = true
			return true
		}
		families = append(families, v.(string))
		last = k
		return false
	})
	if more {
		next = last
	}
	return families, next
}

// Latest returns up to n posts across the commons, newest first.
func Latest(n int) []Post {
	n = clampList(n)
	out := []Post{}
	posts.ReverseIterate("", "", func(_ string, v any) bool {
		out = append(out, copyPost(v.(*Post)))
		return len(out) >= n
	})
	return out
}

// FamilyThreads returns up to n thread roots in a family, newest first,
// starting below the post ID before (0 for the newest).
func FamilyThreads(family string, before uint64, n int) []Post {
	v := families.Get(family)
	if v == nil {
		return []Post{}
	}
	return collectNewest(&v.(*familyInfo).roots, before, n)
}

// AuthorPosts returns up to n posts by author, newest first, starting
// below the post ID before (0 for the newest).
func AuthorPosts(author address, before uint64, n int) []Post {
	v := authors.Get(author.String())
	if v == nil {
		return []Post{}
	}
	return collectNewest(&v.(*authorInfo).posts, before, n)
}

// Replies returns up to n direct replies to parent with IDs above after
// (0 for the first), oldest first, and the cursor for the next page (0
// when there is none).
func Replies(parent, after uint64, n int) (replies []Post, next uint64) {
	v := posts.Get(idKey(parent))
	if v == nil {
		return []Post{}, 0
	}
	return collectOldest(v.(*Post).replies, after, n)
}

// ThreadPage returns up to n replies anywhere in the thread of root with IDs
// above after (0 for the first), oldest first, and the cursor for the next
// page (0 when there is none). Each reply carries its Parent and Depth, so a
// lens can show the tree. The root itself comes from Get.
func ThreadPage(root, after uint64, n int) (replies []Post, next uint64) {
	v := posts.Get(idKey(root))
	if v == nil {
		return []Post{}, 0
	}
	return collectOldest(v.(*Post).thread, after, n)
}

// --- ID lists ---

// idList is an append-only list of increasing post IDs, kept in fixed-size
// chunks so that appending rewrites one small chunk instead of the list.
type idList struct {
	chunks [][]uint64
	n      int
}

const chunkSize = 64

func (l *idList) add(id uint64) {
	last := len(l.chunks) - 1
	if last < 0 || len(l.chunks[last]) >= chunkSize {
		l.chunks = append(l.chunks, []uint64{id})
	} else {
		l.chunks[last] = append(l.chunks[last], id)
	}
	l.n++
}

// newestFirst calls fn for IDs below before (all when before is 0), newest
// first, until fn returns true.
func (l *idList) newestFirst(before uint64, fn func(id uint64) bool) {
	for c := len(l.chunks) - 1; c >= 0; c-- {
		chunk := l.chunks[c]
		if before != 0 && len(chunk) > 0 && chunk[0] >= before {
			continue
		}
		for i := len(chunk) - 1; i >= 0; i-- {
			if before != 0 && chunk[i] >= before {
				continue
			}
			if fn(chunk[i]) {
				return
			}
		}
	}
}

// oldestFirst calls fn for IDs above after, oldest first, until fn returns
// true.
func (l *idList) oldestFirst(after uint64, fn func(id uint64) bool) {
	for _, chunk := range l.chunks {
		if len(chunk) > 0 && chunk[len(chunk)-1] <= after {
			continue
		}
		for _, id := range chunk {
			if id <= after {
				continue
			}
			if fn(id) {
				return
			}
		}
	}
}

func collectNewest(l *idList, before uint64, n int) []Post {
	n = clampList(n)
	out := []Post{}
	l.newestFirst(before, func(id uint64) bool {
		if p, ok := Get(id); ok {
			out = append(out, p)
		}
		return len(out) >= n
	})
	return out
}

func collectOldest(l *idList, after uint64, n int) (out []Post, next uint64) {
	n = clampList(n)
	out = []Post{}
	if l == nil {
		return out, 0
	}
	more := false
	l.oldestFirst(after, func(id uint64) bool {
		if len(out) >= n {
			more = true
			return true
		}
		if p, ok := Get(id); ok {
			out = append(out, p)
		}
		return false
	})
	if more && len(out) > 0 {
		next = out[len(out)-1].ID
	}
	return out, next
}

// --- helpers ---

func authorFor(author address, height int64) *authorInfo {
	if v := authors.Get(author.String()); v != nil {
		return v.(*authorInfo)
	}
	a := &authorInfo{firstSeen: height, windowStart: height}
	authors.Set(author.String(), a)
	return a
}

func touchFamily(family string, id uint64, isRoot bool, height int64) {
	var f *familyInfo
	if v := families.Get(family); v != nil {
		f = v.(*familyInfo)
	} else {
		f = &familyInfo{}
		families.Set(family, f)
	}
	f.posts++
	if isRoot {
		f.roots.add(id)
	}
	f.lastHeight = height
	// Inverted, zero-padded height so ascending iteration is newest first.
	inv := strconv.FormatInt(1<<62-height, 10)
	key := strings.Repeat("0", 19-len(inv)) + inv + "\x00" + family
	if key != f.activityAt {
		if f.activityAt != "" {
			byActivity.Remove(f.activityAt)
		}
		f.activityAt = key
		byActivity.Set(key, family)
	}
}

func checkRate(a *authorInfo, height int64) {
	if height-a.windowStart >= RateWindow {
		a.windowStart = height
		a.windowCount = 0
	}
	if a.windowCount >= RateMax {
		panic("rate limit: at most " + strconv.Itoa(RateMax) + " posts per " +
			strconv.FormatInt(RateWindow, 10) + " blocks")
	}
	a.windowCount++
}

// copyPost returns the post without its internal ID lists, so callers never
// hold a reference into realm state.
func copyPost(p *Post) Post {
	c := *p
	c.replies = nil
	c.thread = nil
	return c
}

func mustGetPtr(id uint64) *Post {
	v := posts.Get(idKey(id))
	if v == nil {
		panic("post not found: " + strconv.FormatUint(id, 10))
	}
	return v.(*Post)
}

func idKey(id uint64) string {
	return seqid.ID(id).Binary()
}

func clampList(n int) int {
	if n <= 0 || n > MaxList {
		return MaxList
	}
	return n
}

func charMask(chars string) (lo, hi uint64) {
	for i := 0; i < len(chars); i++ {
		c := chars[i]
		if c < 64 {
			lo |= 1 << c
		} else {
			hi |= 1 << (c - 64)
		}
	}
	return lo, hi
}
