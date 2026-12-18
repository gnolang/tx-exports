package quizone_curation

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"time"
)

type Vote struct {
	Rev               address
	Hash              string
	Stake             int64
	Revealed, Approve bool
	Claimed           bool
}

type QStake struct {
	ID, Cat, CHash, SHash, Status string
	Author, Challenger            address
	ReqHumans                     int
	Stake, CreatedAt, Until, Bond int64
	Claimed                       bool
	Votes                         []*Vote
}

type CatStake struct {
	Slug, Parent, Hash, Status string
	Founder                    address
	Stake                      int64
}

var (
	op                                     address
	lockedStakes, treasury, curationPool   int64
	qs                                     = map[string]*QStake{}
	qOrder                                 []string
	cats                                   = map[string]*CatStake{}
	catOrder                               []string
)

func init(cur realm) { op = cur.Previous().Address() }

func FundCurationPool(cur realm) {
	s := unsafe.OriginSend()
	if !cur.Previous().IsUserCall() || len(s) != 1 || s[0].Denom != "ugnot" || s[0].Amount <= 0 { panic("ugnot required") }
	curationPool += s[0].Amount
}

func SubmitQuestionStake(cur realm, id, cat, cHash, sHash string, strong bool) {
	if !cur.Previous().IsUserCall() || id == "" || cHash == "" || sHash == "" || qs[id] != nil { panic("bad question") }
	stk, hum := int64(1000000), 3
	if strong { stk, hum = 500000, 1 }
	reqUgnot(stk)
	qs[id] = &QStake{ID: id, Cat: cat, CHash: cHash, SHash: sHash, Status: "pending", Author: cur.Previous().Address(), ReqHumans: hum, Stake: stk, CreatedAt: time.Now().Unix()}
	qOrder = append(qOrder, id)
	lockedStakes += stk
	chain.Emit("QuestionStaked", "id", id)
}

func CommitReview(cur realm, id, commitHash string) {
	q, rev := qs[id], cur.Previous().Address()
	if !cur.Previous().IsUserCall() || q == nil || q.Status != "pending" || rev == q.Author || len(commitHash) != 64 { panic("bad commit") }
	for _, v := range q.Votes { if v.Rev == rev { panic("dup") } }
	reqUgnot(100000)
	q.Votes = append(q.Votes, &Vote{Rev: rev, Hash: commitHash, Stake: 100000})
	lockedStakes += 100000
}

func RevealReview(cur realm, id string, approve bool, salt string) {
	q, rev := qs[id], cur.Previous().Address()
	if !cur.Previous().IsUserCall() || q == nil || q.Status != "pending" { panic("bad reveal") }
	var vote *Vote
	for _, v := range q.Votes { if v.Rev == rev { vote = v; break } }
	if vote == nil || vote.Revealed { panic("missing or replayed") }
	vs := "false"
	if approve { vs = "true" }
	sum := sha256.Sum256([]byte(rev.String() + ":" + vs + ":" + salt))
	if hex.EncodeToString(sum[:]) != vote.Hash { panic("hash mismatch") }
	vote.Revealed, vote.Approve = true, approve
}

func FinalizeQuestion(cur realm, id string) {
	q := qs[id]
	if !cur.Previous().IsUserCall() || q == nil || q.Status != "pending" { panic("not pending") }
	app, rej := 0, 0
	for _, v := range q.Votes { if v.Revealed { if v.Approve { app++ } else { rej++ } } }
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if app >= q.ReqHumans {
		q.Status, q.Until = "approved", time.Now().Unix()+604800
		for _, v := range q.Votes {
			if v.Revealed && v.Approve && !v.Claimed {
				v.Claimed = true; lockedStakes -= v.Stake
				b.SendCoins(cur.Address(), v.Rev, chain.Coins{chain.NewCoin("ugnot", v.Stake)})
			}
		}
		return
	}
	if rej >= q.ReqHumans {
		q.Status, q.Claimed = "rejected", true
		lockedStakes -= q.Stake
		each := ((q.Stake * 3000) / 10000) / int64(rej)
		dist := int64(0)
		for _, v := range q.Votes {
			if v.Revealed && !v.Approve && !v.Claimed {
				v.Claimed = true; lockedStakes -= v.Stake; dist += each
				b.SendCoins(cur.Address(), v.Rev, chain.Coins{chain.NewCoin("ugnot", v.Stake+each)})
			}
		}
		treasury += q.Stake - dist
		return
	}
	panic("insufficient reviews")
}

func ChallengeQuestion(cur realm, id, reason string) {
	q, c := qs[id], cur.Previous().Address()
	if !cur.Previous().IsUserCall() || q == nil || q.Status != "approved" || time.Now().Unix() > q.Until || c == q.Author || reason == "" { panic("bad challenge") }
	reqUgnot(500000)
	q.Status, q.Challenger, q.Bond = "challenged", c, 500000
	lockedStakes += 500000
}

func ResolveChallenge(cur realm, id string, upheld bool) {
	q := qs[id]
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != op || q == nil || q.Status != "challenged" { panic("denied") }
	if upheld {
		q.Status = "slashed"; lockedStakes -= q.Bond
		reward := (q.Stake * 3000) / 10000
		if !q.Claimed { q.Claimed = true; lockedStakes -= q.Stake; treasury += q.Stake - reward } else { if reward > curationPool { reward = curationPool }; curationPool -= reward }
		banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), q.Challenger, chain.Coins{chain.NewCoin("ugnot", q.Bond+reward)})
		return
	}
	q.Status = "approved"; lockedStakes -= q.Bond; curationPool += q.Bond / 2; treasury += q.Bond - q.Bond/2; q.Bond = 0
}

func ProposeCategoryStake(cur realm, slug, parent, hash string) {
	if !cur.Previous().IsUserCall() || slug == "" || hash == "" || cats[slug] != nil { panic("bad cat") }
	reqUgnot(2000000)
	cats[slug] = &CatStake{Slug: slug, Parent: parent, Hash: hash, Status: "incubating", Founder: cur.Previous().Address(), Stake: 2000000}
	catOrder = append(catOrder, slug); lockedStakes += 2000000
}

func FinalizeCategory(cur realm, slug, outcome string) {
	c := cats[slug]
	if !cur.Previous().IsUserCall() || cur.Previous().Address() != op || c == nil || c.Status != "incubating" { panic("denied") }
	lockedStakes -= c.Stake
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if outcome == "graduated" {
		c.Status = "graduated"; bonus := int64(100000); if bonus > curationPool { bonus = curationPool }; curationPool -= bonus
		b.SendCoins(cur.Address(), c.Founder, chain.Coins{chain.NewCoin("ugnot", c.Stake+bonus)})
	} else if outcome == "dormant" {
		c.Status = "dormant"; fee := c.Stake / 10; treasury += fee
		b.SendCoins(cur.Address(), c.Founder, chain.Coins{chain.NewCoin("ugnot", c.Stake-fee)})
	} else if outcome == "fraud" { c.Status = "forfeited"; treasury += c.Stake } else { panic("bad outcome") }
}

func reqUgnot(exp int64) {
	s := unsafe.OriginSend()
	if len(s) != 1 || s[0].Denom != "ugnot" || s[0].Amount != exp { panic("exact ugnot") }
}

func Render(p string) string {
	s := "# QuiZone Curation & Stakes\n\n- Locked Stakes: `" + strconv.FormatInt(lockedStakes, 10) + "` ugnot\n- Curation Pool: `" + strconv.FormatInt(curationPool, 10) + "` ugnot\n- Treasury: `" + strconv.FormatInt(treasury, 10) + "` ugnot\n\n## Staked Questions (" + strconv.Itoa(len(qOrder)) + ")\n"
	for _, id := range qOrder { q := qs[id]; s += "- `" + q.ID + "` (" + q.Cat + ") · **" + q.Status + "**\n" }
	s += "\n## Category Stakes (" + strconv.Itoa(len(catOrder)) + ")\n"
	for _, sl := range catOrder { c := cats[sl]; s += "- `" + c.Slug + "` · **" + c.Status + "**\n" }
	return s
}
