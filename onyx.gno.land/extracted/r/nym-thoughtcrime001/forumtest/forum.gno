// Package forum implements Thoughtcrime: a decentralized, autonomous
// discussion forum. All data and logic live on-chain; there is no admin,
// no global ban, no pause switch and no way for anyone to delete posts.
// The realm is private (see gnomod.toml): its owner can re-upload new code, which resets all state.
package forumtest

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nym-thoughtcrime001/config"
)

const (
	MaxBodyBytes  = 4096
	MaxTitleBytes = 120
	MaxNickBytes  = 24
	MaxBioBytes   = 512
	MaxTags       = 5
	MaxTagBytes   = 24
	PageSize      = 10

	MaxCategoryBytes = 24

	Denom = "ugnot"
)

// Fees (ugnot; 1 GNOT = 1_000_000 ugnot) are read from the config realm, whose
// owner can change them within hard limits fixed in that realm's code.
func feeThread() int64 { return config.FeeThread() }
func feeReply() int64  { return config.FeeReply() }
func tipFeePct() int64 { return config.TipFeePct() }

// realmPath is this realm's gnoweb path; deploy.sh sets it to match the deployed package path.
const realmPath = "/r/nym-thoughtcrime001/forumtest"

// FeeRecipient receives all fees. It is fixed at deploy time and can never
// be changed, so no administrator action exists.
const FeeRecipient = address("g1x5m23y82leqyck20gecs7es35ke2vp0pk9lm3r")

// featured is only a default suggestion for the markdown Render() header.
// Any category matching the format checked by validCategory may be used;
// clients decide which categories they show.
var categories = []string{"general", "technology", "politics", "science", "culture", "meta"}

type Thread struct {
	ID       int
	Category string
	Title    string
	Body     string
	Author   address
	Created  int64 // unix seconds
	Tags     []string
	Replies  []*Comment
	Score    int
	Tips     int64
}

type Comment struct {
	ID      int // 1-based within thread
	Author  address
	Body    string
	Created int64
	QuoteOf int // 0 = none
	Score   int
	Tips    int64
}

type Profile struct {
	Nick string
	Bio  string
}

var (
	threads   []*Thread
	profiles  = avl.NewTree() // address -> *Profile
	votes     = avl.NewTree() // "t:<id>:<addr>" / "r:<tid>:<rid>:<addr>" -> int (+1/-1)
	tagIndex  = avl.NewTree() // tag -> []int thread ids
	nickTaken = avl.NewTree() // lowercase nick -> address
)

// ---------- helpers ----------

func caller(cur realm) (address, bool) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	p := cur.Previous()
	return p.Address(), p.IsUserCall()
}

func now() int64 { return time.Now().Unix() }

// requireFee checks that exactly `fee` ugnot was sent by a direct user call
// and forwards it to FeeRecipient.
func requireFee(cur realm, direct bool, fee int64) {
	sent := unsafe.OriginSend()
	if fee == 0 {
		if len(sent) != 0 {
			panic("this operation is free; do not send coins")
		}
		return
	}
	if !direct {
		panic("paid operations must be called directly by a user")
	}
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount != fee {
		panic(ufmt.Sprintf("send exactly %d%s", fee, Denom))
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), FeeRecipient, chain.NewCoins(chain.NewCoin(Denom, fee)))
}

func validCategory(c string) bool {
	if c == "" || len(c) > MaxCategoryBytes {
		return false
	}
	for _, r := range c {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-') {
			return false
		}
	}
	return true
}

func parseTags(s string) []string {
	var out []string
	seen := map[string]bool{}
	for _, t := range strings.Split(s, ",") {
		t = strings.ToLower(strings.TrimSpace(t))
		if t == "" || seen[t] {
			continue
		}
		if len(t) > MaxTagBytes {
			panic("tag too long")
		}
		for _, r := range t {
			if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-' || r == '_') {
				panic("tags may contain only a-z, 0-9, - and _")
			}
		}
		seen[t] = true
		out = append(out, t)
	}
	if len(out) > MaxTags {
		panic("too many tags")
	}
	return out
}

func checkBody(b string) string {
	b = strings.TrimSpace(b)
	if b == "" {
		panic("empty body")
	}
	if len(b) > MaxBodyBytes {
		panic(ufmt.Sprintf("body exceeds %d bytes", MaxBodyBytes))
	}
	return b
}

func getThread(id int) *Thread {
	if id < 1 || id > len(threads) {
		panic("no such thread")
	}
	return threads[id-1]
}

func getReply(t *Thread, rid int) *Comment {
	if rid < 1 || rid > len(t.Replies) {
		panic("no such reply")
	}
	return t.Replies[rid-1]
}

// ---------- write API ----------

// SetNickname sets a unique pseudonym (empty clears it).
func SetNickname(cur realm, nick string) {
	who, _ := caller(cur)
	setNickname(who, nick)
}

func setNickname(who address, nick string) {
	nick = strings.TrimSpace(nick)
	if len(nick) > MaxNickBytes {
		panic("nickname too long")
	}
	for _, r := range nick {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '_' || r == '-') {
			panic("nickname may contain only letters, digits, _ and -")
		}
	}
	p := profileOf(who)
	if p.Nick != "" {
		nickTaken.Remove(strings.ToLower(p.Nick))
	}
	if nick != "" {
		key := strings.ToLower(nick)
		if o := nickTaken.Get(key); o != nil && o.(address) != who {
			panic("nickname already taken")
		}
		nickTaken.Set(key, who)
	}
	p.Nick = nick
}

// SetBio sets the profile description (plain text).
func SetBio(cur realm, bio string) {
	who, _ := caller(cur)
	setBio(who, bio)
}

func setBio(who address, bio string) {
	bio = strings.TrimSpace(bio)
	if len(bio) > MaxBioBytes {
		panic("bio too long")
	}
	profileOf(who).Bio = bio
}

// CreateThread creates a thread. Requires sending exactly 0.1 GNOT.
// tags is a comma-separated list. Returns the thread id.
func CreateThread(cur realm, category, title, body, tags string) int {
	who, direct := caller(cur)
	return createThread(cur, who, direct, category, title, body, tags)
}

func createThread(cur realm, who address, direct bool, category, title, body, tags string) int {
	category = strings.ToLower(strings.TrimSpace(category))
	if !validCategory(category) {
		panic("invalid category (a-z, 0-9, -, up to 24 bytes)")
	}
	title = strings.TrimSpace(title)
	if title == "" || len(title) > MaxTitleBytes || strings.Contains(title, "\n") {
		panic("invalid title (1-120 bytes, single line)")
	}
	body = checkBody(body)
	tg := parseTags(tags)
	requireFee(cur, direct, feeThread())

	id := len(threads) + 1
	threads = append(threads, &Thread{
		ID: id, Category: category, Title: title, Body: body,
		Author: who, Created: now(), Tags: tg,
	})
	for _, t := range tg {
		var ids []int
		if v := tagIndex.Get(t); v != nil {
			ids = v.([]int)
		}
		tagIndex.Set(t, append(ids, id))
	}
	return id
}

// Reply adds a reply to a thread; quoteOf is a reply id to quote (0 = none).
// Requires sending exactly 0.01 GNOT. Returns the reply id.
func Reply(cur realm, threadID int, quoteOf int, body string) int {
	who, direct := caller(cur)
	return reply(cur, who, direct, threadID, quoteOf, body)
}

func reply(cur realm, who address, direct bool, threadID int, quoteOf int, body string) int {
	t := getThread(threadID)
	body = checkBody(body)
	if quoteOf != 0 {
		getReply(t, quoteOf)
	}
	requireFee(cur, direct, feeReply())
	r := &Comment{ID: len(t.Replies) + 1, Author: who, Body: body, Created: now(), QuoteOf: quoteOf}
	t.Replies = append(t.Replies, r)
	return r.ID
}

// Vote rates a post: kind "t" (thread) or "r" (reply); replyID only for "r".
// up=true is +1, false is -1. Voting again with the same value withdraws it.
// Free. Authors cannot vote on their own posts.
func Vote(cur realm, threadID, replyID int, up bool) {
	who, _ := caller(cur)
	vote(who, threadID, replyID, up)
}

func vote(who address, threadID, replyID int, up bool) {
	t := getThread(threadID)
	val := 1
	if !up {
		val = -1
	}
	var key string
	var author address
	if replyID == 0 {
		key = ufmt.Sprintf("t:%d:%s", threadID, who)
		author = t.Author
	} else {
		r := getReply(t, replyID)
		key = ufmt.Sprintf("r:%d:%d:%s", threadID, replyID, who)
		author = r.Author
	}
	if author == who {
		panic("cannot vote on your own post")
	}
	old := 0
	if v := votes.Get(key); v != nil {
		old = v.(int)
	}
	nw := val
	if old == val {
		nw = 0
	}
	if nw == 0 {
		votes.Remove(key)
	} else {
		votes.Set(key, nw)
	}
	delta := nw - old
	if replyID == 0 {
		t.Score += delta
	} else {
		getReply(t, replyID).Score += delta
	}
}

// Tip sends the attached coins (ugnot) to the post's author; 1% goes to
// FeeRecipient. replyID 0 tips the thread itself.
func Tip(cur realm, threadID, replyID int) {
	who, direct := caller(cur)
	tip(cur, who, direct, threadID, replyID)
}

func tip(cur realm, who address, direct bool, threadID, replyID int) {
	if !direct {
		panic("tips must be sent directly by a user")
	}
	t := getThread(threadID)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount < 100 {
		panic("send at least 100ugnot")
	}
	amt := sent[0].Amount
	var author address
	var r *Comment
	if replyID == 0 {
		author = t.Author
	} else {
		r = getReply(t, replyID)
		author = r.Author
	}
	if author == who {
		panic("cannot tip yourself")
	}
	fee := amt * tipFeePct() / 100
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), author, chain.NewCoins(chain.NewCoin(Denom, amt-fee)))
	if fee > 0 {
		b.SendCoins(cur.Address(), FeeRecipient, chain.NewCoins(chain.NewCoin(Denom, fee)))
	}
	if r == nil {
		t.Tips += amt - fee
	} else {
		r.Tips += amt - fee
	}
}

func profileOf(a address) *Profile {
	if v := profiles.Get(a.String()); v != nil {
		return v.(*Profile)
	}
	p := &Profile{}
	profiles.Set(a.String(), p)
	return p
}

// ---------- read API for independent clients ----------

func ThreadCount() int { return len(threads) }

// Categories returns the suggested categories (any valid one is accepted).
func Categories() string { return strings.Join(categories, ",") }

// DisplayName returns the nickname or a shortened address.
func DisplayName(a address) string {
	if v := profiles.Get(a.String()); v != nil {
		if n := v.(*Profile).Nick; n != "" {
			return n
		}
	}
	s := a.String()
	return s[:8] + "…" + s[len(s)-4:]
}

// FeesJSON returns the current fees for clients: {"thread":..,"reply":..,"tipPct":..}.
func FeesJSON() string {
	return ufmt.Sprintf(`{"thread":%d,"reply":%d,"tipPct":%d}`, feeThread(), feeReply(), tipFeePct())
}
