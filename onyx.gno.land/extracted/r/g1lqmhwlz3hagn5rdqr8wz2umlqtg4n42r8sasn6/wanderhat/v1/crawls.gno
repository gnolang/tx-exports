package wanderhat

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const (
	maxStopsPerCrawl = 12
	maxCrawlsPerUser = 5
	maxInvitees      = 50
)

type crawl struct {
	ID        string
	Owner     string
	Title     string
	Stops     []string
	Private   bool
	Hidden    bool // hidden by a curator (spam); cannot be joined
	Invitees  []string
	Created   int64
	Pool      int64 // ugnot still held for rewards
	PerFinish int64 // ugnot paid to each finisher while the pool lasts
	Joined    int
	Finishers []string
}

var (
	crawls      = avl.NewTree() // id -> *crawl
	crawlOrder  []string
	crawlsBy    = avl.NewTree() // owner -> count
	finished    = avl.NewTree() // id + "/" + addr -> true
	joinedAt    = avl.NewTree() // id + "/" + addr -> nStamps when the gnome joined
	claimable   = avl.NewTree() // addr -> int64 ugnot
	nextCrawlID int
)

func getCrawl(id string) *crawl {
	v := crawls.Get(id)
	if v == nil {
		return nil
	}
	return v.(*crawl)
}

// CreateCrawl makes a route of stops. stopKeys is comma separated. A private
// crawl (for a mentor and mentees) only admits the listed invitees.
func CreateCrawl(cur realm, title, stopKeys string, private bool, invitees string) string {
	assertNotPaused()
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("create from your own wallet")
	}
	who := prev.Address().String()
	n := 0
	if v := crawlsBy.Get(who); v != nil {
		n = v.(int)
	}
	if n >= maxCrawlsPerUser && !curators.Has(who) {
		panic("you can run at most 5 crawls")
	}
	t := cleanText(title, 60)
	if t == "" {
		panic("give the crawl a title")
	}
	keys := splitList(stopKeys)
	if len(keys) == 0 || len(keys) > maxStopsPerCrawl {
		panic("a crawl needs 1 to 12 stops")
	}
	seen := map[string]bool{}
	for _, k := range keys {
		if seen[k] {
			panic("stop listed twice: " + k)
		}
		seen[k] = true
		if st := getStop(k); st == nil || !st.Active {
			panic("unknown or inactive stop: " + k)
		}
	}
	var inv []string
	if private {
		inv = splitList(invitees)
		if len(inv) > maxInvitees {
			panic("at most 50 invitees")
		}
		for _, a := range inv {
			if !address(a).IsValid() {
				panic("bad invitee address: " + a)
			}
		}
	}
	nextCrawlID++
	id := itoa(nextCrawlID)
	c := &crawl{ID: id, Owner: who, Title: t, Stops: keys, Private: private, Invitees: inv, Created: runtime.ChainHeight()}
	crawls.Set(id, c)
	crawlOrder = append(crawlOrder, id)
	crawlsBy.Set(who, n+1)
	chain.Emit("CrawlCreated", "id", id, "owner", who)
	if !private {
		// Titles are written by anyone, so the home feed only shows the number.
		note("New crawl #" + id + " (" + itoa(len(keys)) + " stops)")
	}
	return id
}

// HideCrawl hides a spam crawl from the lists and stops new joins (curators
// only). Its owner can still close and take back the reward pool.
func HideCrawl(cur realm, id string, hidden bool) {
	assertCurator(cur)
	c := getCrawl(id)
	if c == nil {
		panic("no such crawl")
	}
	c.Hidden = hidden
}

// FundCrawl adds the attached GNOT to a crawl's reward pool. perFinish is
// what each finisher gets (in ugnot) while the pool lasts. Only the crawl's
// owner can fund it, so finishers know who stands behind the reward.
func FundCrawl(cur realm, id string, perFinish int64) {
	assertNotPaused()
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("fund from your own wallet")
	}
	c := getCrawl(id)
	if c == nil {
		panic("no such crawl")
	}
	if c.Owner != prev.Address().String() {
		panic("only the crawl owner can fund it")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("attach GNOT (ugnot) only")
	}
	if perFinish <= 0 || perFinish > sent[0].Amount+c.Pool {
		panic("reward per finisher must be positive and covered by the pool")
	}
	c.Pool += sent[0].Amount
	c.PerFinish = perFinish
	chain.Emit("CrawlFunded", "id", id, "amount", itoa64(sent[0].Amount))
}

// CloseRewards returns what is left in a crawl's pool to its owner.
func CloseRewards(cur realm, id string) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("from your own wallet")
	}
	c := getCrawl(id)
	if c == nil || c.Owner != prev.Address().String() {
		panic("only the crawl owner can close rewards")
	}
	left := c.Pool
	c.Pool = 0
	c.PerFinish = 0
	if left > 0 {
		credit(c.Owner, left)
	}
}

// JoinCrawl puts a crawl on your gnome's route. Stamps you already hold
// count toward finishing, but a GNOT reward is only paid if you earned at
// least one of the route's stamps after joining.
func JoinCrawl(cur realm, id string) {
	assertNotPaused()
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("join from your own wallet")
	}
	who := prev.Address().String()
	c := getCrawl(id)
	if c == nil {
		panic("no such crawl")
	}
	if c.Hidden {
		panic("this crawl was hidden by a curator")
	}
	if c.Private && !contains(c.Invitees, who) && c.Owner != who {
		panic("this is a private crawl")
	}
	g := getGnome(who)
	if g == nil {
		g = newGnome(who)
	}
	if contains(g.Crawls, id) {
		panic("already on this crawl")
	}
	if len(g.Crawls) >= maxCrawlsJoin {
		panic("too many crawls at once")
	}
	g.Crawls = append(g.Crawls, id)
	joinedAt.Set(id+"/"+who, nStamps)
	c.Joined++
	advanceCrawls(g)
}

// ClaimReward sends you everything you have earned from crawl rewards.
func ClaimReward(cur realm) {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("claim from your own wallet")
	}
	who := prev.Address().String()
	v := claimable.Get(who)
	if v == nil || v.(int64) <= 0 {
		panic("nothing to claim")
	}
	amt := v.(int64)
	claimable.Set(who, int64(0)) // effects before interaction
	banker.NewBanker(banker.BankerTypeRealmSend, cur).
		SendCoins(cur.Address(), prev.Address(), chain.Coins{chain.NewCoin("ugnot", amt)})
	chain.Emit("RewardClaimed", "user", who, "amount", itoa64(amt))
}

// advanceCrawls marks any of the gnome's crawls that are now complete.
func advanceCrawls(g *gnome) {
	for _, id := range g.Crawls {
		fk := id + "/" + g.Addr
		if finished.Has(fk) {
			continue
		}
		c := getCrawl(id)
		if c == nil {
			continue
		}
		joined := 0
		if v := joinedAt.Get(fk); v != nil {
			joined = v.(int)
		}
		done, walked := true, false
		for _, k := range c.Stops {
			v := claims.Get(g.Addr + "/" + k)
			if v == nil {
				done = false
				break
			}
			if v.(claim).Seq > joined {
				walked = true
			}
		}
		if !done {
			continue
		}
		finished.Set(fk, true)
		if len(c.Finishers) < 500 {
			c.Finishers = append(c.Finishers, g.Addr)
		}
		chain.Emit("CrawlFinished", "id", id, "user", g.Addr)
		if !c.Private && !c.Hidden {
			note(short(g.Addr) + " finished crawl #" + id)
		}
		if walked && c.PerFinish > 0 && c.Pool >= c.PerFinish && g.Addr != c.Owner {
			c.Pool -= c.PerFinish
			credit(g.Addr, c.PerFinish)
		}
	}
}

func credit(who string, amt int64) {
	cur := int64(0)
	if v := claimable.Get(who); v != nil {
		cur = v.(int64)
	}
	claimable.Set(who, cur+amt)
}

func splitList(s string) []string {
	var out []string
	for _, p := range strings.Split(s, ",") {
		p = strings.TrimSpace(p)
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}
