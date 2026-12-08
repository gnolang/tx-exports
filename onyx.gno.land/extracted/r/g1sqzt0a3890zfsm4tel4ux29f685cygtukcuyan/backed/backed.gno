// Package backed is reward-based crowdfunding on Gno.land.
//
// A creator publishes a campaign with one to four fixed tiers. Backing a tier
// sends exactly its price in ugnot and mints a numbered pass (GRC721) that
// records the campaign, tier, amount and block. Goal campaigns are
// all-or-nothing: the realm holds the money until the deadline, then either the
// recipient withdraws it or each backer takes their own contribution back.
// Flexible and charity campaigns forward every contribution at once.
//
// After a campaign succeeds its creator can open a reward drop: a pool of a
// GRC20 token funded up front, which each eligible pass can claim once.
package backed

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
)

const (
	Denom = "ugnot"

	ModelGoal     = "goal" // all-or-nothing
	ModelFlexible = "flexible"
	ModelCharity  = "charity"

	StatusLive   = "live"
	StatusFunded = "funded"
	StatusFailed = "failed"

	MaxTiers = 4

	MinPrice  int64 = 1_000_000             // 1 GNOT
	MaxPrice  int64 = 1_000_000_000_000     // 1,000,000 GNOT
	MaxGoal   int64 = 1_000_000_000_000_000 // 1,000,000,000 GNOT
	MinGift   int64 = 100_000               // 0.1 GNOT
	MaxSupply       = 10_000

	// Times are seconds of block time. The short minimum is for a testnet,
	// where a whole campaign has to be shown within minutes.
	MinDuration int64 = 120
	MaxDuration int64 = 180 * 24 * 3600

	MaxTitle       = 60
	MaxSummary     = 140
	MaxStory       = 2400
	MaxTierName    = 24
	MaxPerks       = 240
	MaxURL         = 200
	MaxUpdates     = 40
	MaxUpdateTitle = 80
	MaxUpdateBody  = 800
	MaxMessage     = 140
)

var categories = []string{"web3", "startup", "opensource", "games", "creative", "community", "charity"}

type tier struct {
	name   string
	price  int64
	supply int // 0 means unlimited
	perks  string
	minted int
	raised int64
}

type campaign struct {
	id        uint64
	creator   address
	recipient address

	title    string
	summary  string
	story    string
	category string
	model    string
	website  string
	roadmap  string
	art      string

	goal      int64
	createdAt int64
	deadline  int64
	status    string

	tiers []*tier

	raised    int64 // passes and gifts
	matched   int64 // sponsor money added by matching
	refunded  int64
	withdrawn int64

	backers avl.Tree // address -> int64, total ever contributed
	passes  avl.Tree // key(pass id) -> pass id
	gifts   avl.Tree // key(sequence) -> *gift
	updates []*update
	match   *matching
	drops   []uint64
}

// pledge is the permanent record behind a pass. Its id is the token id.
type pledge struct {
	id       uint64
	campaign uint64
	tier     int
	edition  int // position within the tier, from 1
	backer   address
	amount   int64
	height   int64
	at       int64
	refunded bool
}

type gift struct {
	backer  address
	amount  int64
	message string
	at      int64
	height  int64
}

type update struct {
	title  string
	body   string
	at     int64
	height int64
}

var (
	campaigns avl.Tree // key(id) -> *campaign
	pledges   avl.Tree // key(id) -> *pledge
	byBacker  avl.Tree // address/key(pass id) -> pass id, the original contributor
	owned     avl.Tree // address/key(pass id) -> pass id, the current holder
	byCreator avl.Tree // address/key(campaign id) -> campaign id
	givenBy   avl.Tree // address/key(sequence) -> campaign id

	lastCampaign uint64
	lastPledge   uint64
	lastGift     uint64

	// held is the ugnot the realm must have: goal-campaign contributions not yet
	// withdrawn or refunded, plus matching budgets not yet paid out or returned.
	held        int64
	totalRaised int64

	passToken  *grc721.Token
	passLedger *grc721.PrivateLedger
	passTeller grc721.Teller // acts for whoever calls this realm

	webPath   string  // this realm's path on gnoweb, "/r/..."
	realmSelf address // where this realm holds money and token pools
)

func init(cur realm) {
	realmSelf = cur.Address()
	webPath = strings.TrimPrefix(cur.PkgPath(), "gno.land")
	passToken, passLedger = grc721.NewToken("Backed Pass", "BPASS", 0, cur)
	passLedger.RegisterExtension(ownerIndex{})
	passTeller = passLedger.CallerTeller()
}

// CreateCampaign publishes a campaign and returns its id.
//
// tiers holds one line per tier, cheapest first:
//
//	name|price in ugnot|supply (0 for unlimited)|perks
func CreateCampaign(cur realm, title, summary, story, category, model string, goal, deadline int64,
	recipient, website, roadmap, art, tiers string) uint64 {
	creator := userCaller(cur)
	refuseCoins(cur)

	c := &campaign{
		creator:  creator,
		title:    cleanLine(title, "title", MaxTitle),
		summary:  cleanLine(summary, "summary", MaxSummary),
		story:    cleanText(story, "story", MaxStory),
		category: category,
		model:    model,
		website:  cleanURL(website, "website"),
		roadmap:  cleanURL(roadmap, "roadmap"),
		art:      cleanArt(art),
		status:   StatusLive,
		tiers:    parseTiers(tiers),
	}
	if !isCategory(category) {
		panic("unknown category")
	}
	switch model {
	case ModelGoal, ModelFlexible, ModelCharity:
	default:
		panic("model must be goal, flexible or charity")
	}
	if (model == ModelCharity) != (category == "charity") {
		panic("charity campaigns use the charity category and the charity model")
	}
	if goal < MinPrice || goal > MaxGoal {
		panic("goal is out of range")
	}
	c.goal = goal

	now := time.Now().Unix()
	if deadline < now+MinDuration || deadline > now+MaxDuration {
		panic("deadline must be between 2 minutes and 180 days from now")
	}
	c.createdAt, c.deadline = now, deadline

	c.recipient = creator
	if recipient != "" {
		c.recipient = mustAddress(recipient, "recipient")
	}
	if c.recipient == realmSelf {
		panic("the recipient cannot be Backed itself") // money paid there could never leave
	}

	lastCampaign++
	c.id = lastCampaign
	campaigns.Set(key(c.id), c)
	byCreator.Set(creator.String()+"/"+key(c.id), c.id)
	chain.Emit("CampaignCreated", "id", num(c.id), "creator", creator.String(), "model", model)
	return c.id
}

// Back contributes exactly the price of a tier and mints its pass to the
// caller. tierIndex starts at 0.
func Back(cur realm, campaignID uint64, tierIndex int) uint64 {
	backer := userCaller(cur)
	c := mustCampaign(campaignID)
	assertOpen(c)
	if tierIndex < 0 || tierIndex >= len(c.tiers) {
		panic("no such tier")
	}
	t := c.tiers[tierIndex]
	if t.supply > 0 && t.minted >= t.supply {
		panic("this tier is sold out")
	}
	amount := sentCoins()
	if amount != t.price {
		panic("attach exactly the tier price in ugnot")
	}

	lastPledge++
	t.minted++
	t.raised += amount
	p := &pledge{
		id:       lastPledge,
		campaign: c.id,
		tier:     tierIndex,
		edition:  t.minted,
		backer:   backer,
		amount:   amount,
		height:   runtime.ChainHeight(),
		at:       time.Now().Unix(),
	}
	pledges.Set(key(p.id), p)
	c.passes.Set(key(p.id), p.id)
	byBacker.Set(backer.String()+"/"+key(p.id), p.id)
	c.credit(backer, amount)

	if err := passLedger.Mint(backer, tokenID(p.id)); err != nil {
		panic(err)
	}
	receive(cur, c, amount)

	chain.Emit("Backed", "campaign", num(c.id), "pass", num(p.id), "tier", itoa(tierIndex),
		"backer", backer.String(), "amount", i64(amount))
	return p.id
}

// Donate adds any amount to a flexible or charity campaign, without a pass.
func Donate(cur realm, campaignID uint64, message string) {
	backer := userCaller(cur)
	c := mustCampaign(campaignID)
	assertOpen(c)
	if c.model == ModelGoal {
		panic("a goal campaign takes tier contributions only")
	}
	amount := sentCoins()
	if amount < MinGift || amount > MaxPrice {
		panic("send between 0.1 and 1,000,000 GNOT")
	}
	lastGift++
	g := &gift{backer: backer, amount: amount, message: cleanOptional(message, "message", MaxMessage),
		at: time.Now().Unix(), height: runtime.ChainHeight()}
	c.gifts.Set(key(lastGift), g)
	givenBy.Set(backer.String()+"/"+key(lastGift), c.id)
	c.credit(backer, amount)
	receive(cur, c, amount)
	chain.Emit("Donated", "campaign", num(c.id), "backer", backer.String(), "amount", i64(amount))
}

// Finalize closes a goal campaign after its deadline. Anyone may call it: the
// outcome depends only on the amounts.
func Finalize(cur realm, campaignID uint64) string {
	refuseCoins(cur)
	c := mustCampaign(campaignID)
	if c.model != ModelGoal {
		panic("only goal campaigns are finalized")
	}
	if c.status != StatusLive {
		panic("already finalized")
	}
	if time.Now().Unix() < c.deadline {
		panic("the deadline has not passed")
	}
	c.settle()
	return c.status
}

// Withdraw pays a funded goal campaign to its recipient. The creator or the
// recipient may call it, once.
func Withdraw(cur realm, campaignID uint64) int64 {
	refuseCoins(cur)
	c := mustCampaign(campaignID)
	c.settle()
	caller := cur.Previous().Address()
	if caller != c.creator && caller != c.recipient {
		panic("only the creator or the recipient can withdraw")
	}
	if c.model != ModelGoal || c.status != StatusFunded {
		panic("nothing to withdraw: the campaign has not reached its goal")
	}
	if c.withdrawn > 0 {
		panic("already withdrawn")
	}
	amount := c.raised + c.matched
	c.withdrawn = amount
	held -= amount
	pay(cur, c.recipient, amount)
	chain.Emit("Withdrawn", "campaign", num(c.id), "recipient", c.recipient.String(), "amount", i64(amount))
	return amount
}

// Refund returns a contribution of a failed goal campaign to the address that
// made it. The pass stays as a record, without rights.
func Refund(cur realm, passID uint64) int64 {
	refuseCoins(cur)
	p := mustPledge(passID)
	c := mustCampaign(p.campaign)
	c.settle()
	if c.model != ModelGoal || c.status != StatusFailed {
		panic("refunds open only when a goal campaign fails")
	}
	if cur.Previous().Address() != p.backer {
		panic("only the original backer can take this refund")
	}
	if p.refunded {
		panic("already refunded")
	}
	p.refunded = true
	c.refunded += p.amount
	held -= p.amount
	totalRaised -= p.amount
	pay(cur, p.backer, p.amount)
	chain.Emit("Refunded", "campaign", num(c.id), "pass", num(p.id), "backer", p.backer.String(), "amount", i64(p.amount))
	return p.amount
}

// PostUpdate publishes a progress note or a report. Creator only.
func PostUpdate(cur realm, campaignID uint64, title, body string) {
	c := mustCampaign(campaignID)
	if userCaller(cur) != c.creator {
		panic("only the creator can post updates")
	}
	refuseCoins(cur)
	if len(c.updates) >= MaxUpdates {
		panic("update limit reached")
	}
	c.updates = append(c.updates, &update{
		title:  cleanLine(title, "title", MaxUpdateTitle),
		body:   cleanText(body, "update", MaxUpdateBody),
		at:     time.Now().Unix(),
		height: runtime.ChainHeight(),
	})
	chain.Emit("Update", "campaign", num(c.id))
}

// settle moves an expired goal campaign to its outcome. It is idempotent.
func (c *campaign) settle() {
	if c.model != ModelGoal || c.status != StatusLive || time.Now().Unix() < c.deadline {
		return
	}
	if c.raised+c.matched >= c.goal {
		c.status = StatusFunded
	} else {
		c.status = StatusFailed
	}
	chain.Emit("Finalized", "campaign", num(c.id), "status", c.status)
}

func (c *campaign) credit(who address, amount int64) {
	total := amount
	if v, ok := c.backers.Get(who.String()).(int64); ok {
		total += v
	}
	c.backers.Set(who.String(), total)
}

// receive books a contribution that has just arrived, applies sponsor matching,
// and forwards the money at once when the campaign is not all-or-nothing.
func receive(cur realm, c *campaign, amount int64) {
	c.raised += amount
	totalRaised += amount
	match := c.takeMatch(amount)
	if c.model == ModelGoal {
		held += amount // the matched part is already counted in held
		return
	}
	held -= match
	pay(cur, c.recipient, amount+match)
}

func pay(cur realm, to address, amount int64) {
	if amount <= 0 {
		return
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, chain.Coins{{Denom: Denom, Amount: amount}})
}
