// Package thoughtcrime (path …/v1) is the logic of Thoughtcrime: a decentralized discussion forum.
// It validates input, collects fees and renders pages; all data lives in the
// storage realm, which keeps it when the logic is replaced by a newer version
// (see config.SetWriter). Nobody can delete or edit posts.
package tc

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/nym-thoughtcrime001/tc/config"
	"gno.land/r/nym-thoughtcrime001/tc/storage"
)

const (
	MaxBodyBytes  = 4096
	MaxTitleBytes = 120
	MaxNickBytes  = 24
	MaxBioBytes   = 512
	MaxTags       = 5
	MaxTagBytes   = 24
	PageSize      = 10

	Denom = "ugnot"
)

// Fees (ugnot; 1 GNOT = 1_000_000 ugnot) are read from the config realm, whose
// owner can change them within hard limits fixed in that realm's code.
func feeThread() int64 { return config.FeeThread() }
func feeReply() int64  { return config.FeeReply() }
func tipFeePct() int64 { return config.TipFeePct() }

// realmPath is this realm's gnoweb path; deploy.sh sets it to match the deployed package path.
const realmPath = "/r/nym-thoughtcrime001/tc/v1"

// FeeRecipient receives all fees. It is fixed in this version's code.
const FeeRecipient = address("g1x5m23y82leqyck20gecs7es35ke2vp0pk9lm3r")

// ---------- helpers ----------

func caller(cur realm) (address, bool) {
	if !cur.IsCurrent() {
		panic("invalid realm")
	}
	p := cur.Previous()
	return p.Address(), p.IsUserCall()
}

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

func validTag(t string) bool {
	if t == "" || len(t) > MaxTagBytes {
		return false
	}
	for _, r := range t {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '-' || r == '_') {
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
		if !validTag(t) {
			panic("tags may contain only a-z, 0-9, - and _")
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

func getThread(id int) *storage.Thread {
	t := storage.GetThread(id)
	if t == nil {
		panic("no such thread")
	}
	return t
}

func getReply(t *storage.Thread, rid int) *storage.Reply {
	r := t.Reply(rid)
	if r == nil {
		panic("no such reply")
	}
	return r
}

// ---------- write API ----------

// SetNickname sets a unique pseudonym (empty clears it).
func SetNickname(cur realm, nick string) {
	who, _ := caller(cur)
	setNickname(cur, who, nick)
}

func setNickname(cur realm, who address, nick string) {
	nick = strings.TrimSpace(nick)
	if len(nick) > MaxNickBytes {
		panic("nickname too long")
	}
	for _, r := range nick {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '_' || r == '-') {
			panic("nickname may contain only letters, digits, _ and -")
		}
	}
	storage.SetNick(cross(cur), who, nick)
}

// SetBio sets the profile description (plain text).
func SetBio(cur realm, bio string) {
	who, _ := caller(cur)
	setBio(cur, who, bio)
}

func setBio(cur realm, who address, bio string) {
	bio = strings.TrimSpace(bio)
	if len(bio) > MaxBioBytes {
		panic("bio too long")
	}
	storage.SetBio(cross(cur), who, bio)
}

// CreateThread creates a thread. Requires sending exactly FeeThread ugnot.
// tags is an optional comma-separated list. Returns the thread id.
func CreateThread(cur realm, title, body, tags string) int {
	who, direct := caller(cur)
	return createThread(cur, who, direct, title, body, tags)
}

func createThread(cur realm, who address, direct bool, title, body, tags string) int {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > MaxTitleBytes || strings.Contains(title, "\n") {
		panic("invalid title (1-120 bytes, single line)")
	}
	body = checkBody(body)
	tg := parseTags(tags)
	requireFee(cur, direct, feeThread())
	return storage.AddThread(cross(cur), who, title, body, tg)
}

// Reply adds a reply to a thread; quoteOf is a reply id to quote (0 = none).
// Requires sending exactly FeeReply ugnot. Returns the reply id.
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
	return storage.AddReply(cross(cur), threadID, who, quoteOf, body)
}

// Vote rates a thread (replyID 0) or a reply. up=true is +1, false is -1.
// Voting again with the same value withdraws it. Free. Authors cannot vote
// on their own posts.
func Vote(cur realm, threadID, replyID int, up bool) {
	who, _ := caller(cur)
	vote(cur, who, threadID, replyID, up)
}

func vote(cur realm, who address, threadID, replyID int, up bool) {
	t := getThread(threadID)
	author := t.Author
	if replyID != 0 {
		author = getReply(t, replyID).Author
	}
	if author == who {
		panic("cannot vote on your own post")
	}
	val := 1
	if !up {
		val = -1
	}
	if storage.VoteOf(threadID, replyID, who) == val {
		val = 0
	}
	storage.SetVote(cross(cur), threadID, replyID, who, val)
}

// Tip sends the attached coins (ugnot) to the post's author; TipFeePct
// percent goes to FeeRecipient. replyID 0 tips the thread itself.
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
	author := t.Author
	if replyID != 0 {
		author = getReply(t, replyID).Author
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
	storage.AddTip(cross(cur), threadID, replyID, amt-fee)
}

// ---------- read API for independent clients ----------

func ThreadCount() int { return storage.ThreadCount() }

// DisplayName returns the nickname or a shortened address.
func DisplayName(a address) string {
	if n, _ := storage.GetProfile(a.String()); n != "" {
		return n
	}
	s := a.String()
	return s[:8] + "…" + s[len(s)-4:]
}

// FeesJSON returns the current fees for clients: {"thread":..,"reply":..,"tipPct":..}.
func FeesJSON() string {
	return ufmt.Sprintf(`{"thread":%d,"reply":%d,"tipPct":%d}`, feeThread(), feeReply(), tipFeePct())
}
