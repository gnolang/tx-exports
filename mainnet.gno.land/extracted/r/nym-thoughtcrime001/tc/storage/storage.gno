// Package storage holds all data of Thoughtcrime: threads, replies, votes,
// tips and profiles. Its code is immutable and has no delete or edit
// operation, so whatever was written stays readable forever.
//
// Only one realm may write: the logic realm named by config.Writer() (the
// owner can schedule a different one, which takes effect after a delay).
// The logic realm validates input and collects fees; this realm only keeps
// the data consistent (ids, indexes, scores, unique nicknames).
// Anyone may read through the exported functions below.
package storage

import (
	"chain"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-thoughtcrime001/tc/config"
)

// Thread is a top-level post. Values returned to other realms are read-only:
// modifying them outside this realm panics.
type Thread struct {
	ID      int
	Title   string
	Body    string
	Author  address
	Created int64 // unix seconds
	Tags    []string
	Score   int
	Tips    int64     // ugnot received by the author
	replies *avl.Tree // pad(id) -> *Reply
}

// Reply is a post inside a thread; ID is 1-based within the thread.
type Reply struct {
	ID      int
	Author  address
	Body    string
	Created int64
	QuoteOf int // 0 = none
	Score   int
	Tips    int64
}

// Profile is a user's public profile.
type Profile struct {
	Nick string
	Bio  string
}

var (
	threads   = avl.NewTree() // pad(id) -> *Thread
	top       = avl.NewTree() // scoreKey(score, id) -> *Thread
	byTag     = avl.NewTree() // tag -> *avl.Tree(pad(id) -> *Thread)
	byAuthor  = avl.NewTree() // address -> *avl.Tree(pad(id) -> *Thread)
	tagCount  = avl.NewTree() // tag -> int
	tagTop    = avl.NewTree() // pad(count) + ":" + tag -> tag
	votes     = avl.NewTree() // voteKey -> int (+1/-1)
	profiles  = avl.NewTree() // address -> *Profile
	nickTaken = avl.NewTree() // lowercase nick -> address
)

// ---------- keys ----------

func pad(n int) string {
	s := strconv.Itoa(n)
	if len(s) < 10 {
		s = strings.Repeat("0", 10-len(s)) + s
	}
	return s
}

// scoreKey orders by score, then id (scores are shifted to stay non-negative).
func scoreKey(score, id int) string { return pad(score+1_000_000_000) + ":" + pad(id) }

func voteKey(threadID, replyID int, voter address) string {
	return strconv.Itoa(threadID) + ":" + strconv.Itoa(replyID) + ":" + voter.String()
}

func subtree(t *avl.Tree, key string) *avl.Tree {
	if v := t.Get(key); v != nil {
		return v.(*avl.Tree)
	}
	s := avl.NewTree()
	t.Set(key, s)
	return s
}

// ---------- write API (current writer realm only) ----------

func assertWriter(cur realm) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	if cur.Previous().PkgPath() != config.Writer() {
		panic("unauthorized: only " + config.Writer() + " may write")
	}
}

// AddThread stores a thread and returns its id.
func AddThread(cur realm, author address, title, body string, tags []string) int {
	assertWriter(cur)
	return addThread(author, title, body, tags)
}

func addThread(author address, title, body string, tags []string) int {
	id := threads.Size() + 1
	tg := make([]string, len(tags))
	copy(tg, tags)
	t := &Thread{ID: id, Title: title, Body: body, Author: author, Created: time.Now().Unix(), Tags: tg, replies: avl.NewTree()}
	k := pad(id)
	threads.Set(k, t)
	top.Set(scoreKey(0, id), t)
	subtree(byAuthor, author.String()).Set(k, t)
	for _, g := range tg {
		subtree(byTag, g).Set(k, t)
		n := 0
		if v := tagCount.Get(g); v != nil {
			n = v.(int)
			tagTop.Remove(pad(n) + ":" + g)
		}
		tagCount.Set(g, n+1)
		tagTop.Set(pad(n+1)+":"+g, g)
	}
	chain.Emit("Thread", "id", strconv.Itoa(id), "author", author.String())
	return id
}

// AddReply stores a reply and returns its id within the thread.
func AddReply(cur realm, threadID int, author address, quoteOf int, body string) int {
	assertWriter(cur)
	return addReply(threadID, author, quoteOf, body)
}

func addReply(threadID int, author address, quoteOf int, body string) int {
	t := mustThread(threadID)
	if quoteOf != 0 {
		mustReply(t, quoteOf)
	}
	r := &Reply{ID: t.replies.Size() + 1, Author: author, Body: body, Created: time.Now().Unix(), QuoteOf: quoteOf}
	t.replies.Set(pad(r.ID), r)
	chain.Emit("Reply", "thread", strconv.Itoa(threadID), "id", strconv.Itoa(r.ID), "author", author.String())
	return r.ID
}

// SetVote records voter's vote (+1, -1, or 0 to withdraw) on a thread
// (replyID 0) or a reply, and updates the score.
func SetVote(cur realm, threadID, replyID int, voter address, val int) {
	assertWriter(cur)
	setVote(threadID, replyID, voter, val)
}

func setVote(threadID, replyID int, voter address, val int) {
	if val < -1 || val > 1 {
		panic("invalid vote")
	}
	t := mustThread(threadID)
	var r *Reply
	if replyID != 0 {
		r = mustReply(t, replyID)
	}
	key := voteKey(threadID, replyID, voter)
	old := VoteOf(threadID, replyID, voter)
	if val == 0 {
		votes.Remove(key)
	} else {
		votes.Set(key, val)
	}
	if r != nil {
		r.Score += val - old
		return
	}
	top.Remove(scoreKey(t.Score, t.ID))
	t.Score += val - old
	top.Set(scoreKey(t.Score, t.ID), t)
}

// AddTip records amount (ugnot, already paid out) for a thread or reply.
func AddTip(cur realm, threadID, replyID int, amount int64) {
	assertWriter(cur)
	addTip(threadID, replyID, amount)
}

func addTip(threadID, replyID int, amount int64) {
	t := mustThread(threadID)
	if replyID == 0 {
		t.Tips += amount
	} else {
		mustReply(t, replyID).Tips += amount
	}
}

// SetNick sets who's nickname ("" clears it); nicknames are unique, case-insensitive.
func SetNick(cur realm, who address, nick string) {
	assertWriter(cur)
	setNick(who, nick)
}

func setNick(who address, nick string) {
	p := profileOf(who)
	if nick != "" {
		if o := nickTaken.Get(strings.ToLower(nick)); o != nil && o.(address) != who {
			panic("nickname already taken")
		}
	}
	if p.Nick != "" {
		nickTaken.Remove(strings.ToLower(p.Nick))
	}
	if nick != "" {
		nickTaken.Set(strings.ToLower(nick), who)
	}
	p.Nick = nick
}

// SetBio sets who's profile description.
func SetBio(cur realm, who address, bio string) {
	assertWriter(cur)
	profileOf(who).Bio = bio
}

func profileOf(a address) *Profile {
	if v := profiles.Get(a.String()); v != nil {
		return v.(*Profile)
	}
	p := &Profile{}
	profiles.Set(a.String(), p)
	return p
}

func mustThread(id int) *Thread {
	t := GetThread(id)
	if t == nil {
		panic("no such thread")
	}
	return t
}

func mustReply(t *Thread, id int) *Reply {
	r := t.Reply(id)
	if r == nil {
		panic("no such reply")
	}
	return r
}

// ---------- read API ----------

// ThreadCount returns the number of threads (ids are 1..ThreadCount()).
func ThreadCount() int { return threads.Size() }

// GetThread returns a thread or nil.
func GetThread(id int) *Thread {
	if v := threads.Get(pad(id)); v != nil {
		return v.(*Thread)
	}
	return nil
}

func collect(t *avl.Tree, offset, count int, newestFirst bool) []*Thread {
	var out []*Thread
	cb := func(_ string, v any) bool {
		out = append(out, v.(*Thread))
		return false
	}
	if newestFirst {
		t.ReverseIterateByOffset(offset, count, cb)
	} else {
		t.IterateByOffset(offset, count, cb)
	}
	return out
}

// Newest returns up to count threads, newest first, skipping offset.
func Newest(offset, count int) []*Thread { return collect(threads, offset, count, true) }

// Top returns up to count threads by score (ties: newer first), skipping offset.
func Top(offset, count int) []*Thread { return collect(top, offset, count, true) }

// TagSize returns the number of threads with tag.
func TagSize(tag string) int {
	if v := byTag.Get(tag); v != nil {
		return v.(*avl.Tree).Size()
	}
	return 0
}

// ByTag returns threads with tag, newest first.
func ByTag(tag string, offset, count int) []*Thread {
	if v := byTag.Get(tag); v != nil {
		return collect(v.(*avl.Tree), offset, count, true)
	}
	return nil
}

// AuthorSize returns the number of threads started by addr.
func AuthorSize(addr string) int {
	if v := byAuthor.Get(addr); v != nil {
		return v.(*avl.Tree).Size()
	}
	return 0
}

// ByAuthor returns threads started by addr, newest first.
func ByAuthor(addr string, offset, count int) []*Thread {
	if v := byAuthor.Get(addr); v != nil {
		return collect(v.(*avl.Tree), offset, count, true)
	}
	return nil
}

// TopTags returns up to n most used tags and their thread counts.
func TopTags(n int) (tags []string, counts []int) {
	tagTop.ReverseIterateByOffset(0, n, func(_ string, v any) bool {
		g := v.(string)
		tags = append(tags, g)
		counts = append(counts, tagCount.Get(g).(int))
		return false
	})
	return
}

// ReplyCount returns the number of replies (ids are 1..ReplyCount()).
func (t *Thread) ReplyCount() int { return t.replies.Size() }

// Reply returns a reply or nil.
func (t *Thread) Reply(id int) *Reply {
	if v := t.replies.Get(pad(id)); v != nil {
		return v.(*Reply)
	}
	return nil
}

// Replies returns up to count replies, oldest first, skipping offset.
func (t *Thread) Replies(offset, count int) []*Reply {
	var out []*Reply
	t.replies.IterateByOffset(offset, count, func(_ string, v any) bool {
		out = append(out, v.(*Reply))
		return false
	})
	return out
}

// VoteOf returns voter's current vote (+1, -1 or 0) on a thread or reply.
func VoteOf(threadID, replyID int, voter address) int {
	if v := votes.Get(voteKey(threadID, replyID, voter)); v != nil {
		return v.(int)
	}
	return 0
}

// GetProfile returns addr's nickname and bio ("" if unset).
func GetProfile(addr string) (nick, bio string) {
	if v := profiles.Get(addr); v != nil {
		p := v.(*Profile)
		return p.Nick, p.Bio
	}
	return "", ""
}

// Render shows where the forum lives; the data is read through the logic realm.
func Render(_ string) string {
	w := config.Writer()
	s := "# Thoughtcrime storage\n\nThreads: " + strconv.Itoa(ThreadCount()) +
		"\n\nCurrent forum: [" + w + "](" + strings.TrimPrefix(w, "gno.land") + ")\n"
	if p, at := config.PendingWriter(); p != "" {
		s += "\nScheduled change to `" + p + "` at " + time.Unix(at, 0).UTC().Format("2006-01-02 15:04 UTC") + "\n"
	}
	return s
}
