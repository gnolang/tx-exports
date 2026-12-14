package tavernfund

// TavernFund — crowdfunding for the tavern.
// A creator opens a campaign with a funding goal (ugnot) and a deadline
// (unix seconds). Backers pledge test GNOT. When the deadline passes:
//   - if the goal was reached, anyone may call Release and the full amount
//     goes to the creator;
//   - if the goal was missed, each backer may call ClaimRefund and get their
//     own pledges back.
// All money moves are real on-chain transfers of the realm's balance;
// no funds are ever locked without a way out (release or refund).

import (
	"strings"
	"time"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// DenomUgnot is the only accepted coin.
const DenomUgnot = "ugnot"

const (
	// MinGoal is 1 GNOT; MaxGoal is 1,000,000 GNOT.
	MinGoal = 1_000_000
	MaxGoal = 1_000_000_000_000
	// MinPledge is 0.001 GNOT.
	MinPledge = 1_000
	// MaxPledge is 1,000,000 GNOT per single pledge call.
	MaxPledge = 1_000_000_000_000
	// MaxTitleLen / MaxDescLen bound stored text.
	MaxTitleLen = 80
	MaxDescLen  = 500
	// MinDuration is 1 hour; MaxDuration is 90 days.
	MinDuration = 3600
	MaxDuration = 90 * 24 * 3600
	// MaxCampaigns caps stored campaigns; MaxPledges caps pledges per campaign.
	MaxCampaigns       = 200
	MaxPledgesPerCamp = 1000
)

// Campaign is one crowdfunding round.
type Campaign struct {
	ID          int
	Creator     address
	Title       string
	Description string
	Goal        int64 // ugnot
	Raised      int64 // ugnot, sum of pledges
	Deadline    int64 // unix seconds
	CreatedAt   int64 // unix seconds
	Released    bool
	Cancelled   bool
}

// Pledge is one backer's contribution to one campaign.
type PledgeRecord struct {
	CampaignID int
	Backer     address
	Amount     int64 // ugnot
	Refunded   bool
}

var (
	campaigns      []*Campaign
	pledges        []*PledgeRecord
	nextCampaignID = 1
)

// nowUnix returns the current block time as unix seconds.
func nowUnix() int64 {
	return time.Now().Unix()
}

// sanitize strips characters that would break the markdown render.
func sanitize(s string) string {
	r := strings.NewReplacer("|", " ", "\n", " ", "\r", " ", "`", "'", "[", "(", "]", ")")
	return strings.TrimSpace(r.Replace(s))
}

// getCampaign returns the campaign with id, or nil.
func getCampaign(id int) *Campaign {
	for _, c := range campaigns {
		if c.ID == id {
			return c
		}
	}
	return nil
}

// statusOf returns one of: cancelled, released, funded, open, failed.
func statusOf(c *Campaign, now int64) string {
	if c.Cancelled {
		return "cancelled"
	}
	if c.Released {
		return "released"
	}
	if c.Raised >= c.Goal {
		return "funded"
	}
	if now >= c.Deadline {
		return "failed"
	}
	return "open"
}

// pledgesOf returns all pledges for a campaign.
func pledgesOf(id int) []*PledgeRecord {
	out := []*PledgeRecord{}
	for _, p := range pledges {
		if p.CampaignID == id {
			out = append(out, p)
		}
	}
	return out
}

// unrefundedOf returns the total unrefunded amount a backer has in a campaign.
func unrefundedOf(id int, backer address) int64 {
	var sum int64
	for _, p := range pledges {
		if p.CampaignID == id && p.Backer == backer && !p.Refunded {
			sum += p.Amount
		}
	}
	return sum
}

// createCampaign validates and records a campaign. Time is an explicit
// parameter so tests can simulate deadlines.
func createCampaign(caller address, title, desc string, goal, deadline, now int64) int {
	title = sanitize(title)
	desc = sanitize(desc)
	if title == "" {
		panic("title must not be empty")
	}
	if len(title) > MaxTitleLen {
		panic("title too long (max 80 chars)")
	}
	if len(desc) > MaxDescLen {
		panic("description too long (max 500 chars)")
	}
	if goal < MinGoal || goal > MaxGoal {
		panic("goal must be between 1 GNOT and 1,000,000 GNOT")
	}
	if deadline < now+MinDuration || deadline > now+MaxDuration {
		panic("deadline must be between 1 hour and 90 days from now")
	}
	if len(campaigns) >= MaxCampaigns {
		panic("too many campaigns")
	}
	id := nextCampaignID
	nextCampaignID++
	campaigns = append(campaigns, &Campaign{
		ID:          id,
		Creator:     caller,
		Title:       title,
		Description: desc,
		Goal:        goal,
		Raised:      0,
		Deadline:    deadline,
		CreatedAt:   now,
	})
	return id
}

// pledgeOn records a pledge of `sent` ugnot. Time is an explicit parameter.
func pledgeOn(caller address, sent int64, id int, now int64) {
	c := getCampaign(id)
	if c == nil {
		panic("campaign not found")
	}
	if c.Cancelled {
		panic("campaign was cancelled")
	}
	if now >= c.Deadline {
		panic("campaign deadline has passed")
	}
	if c.Released {
		panic("campaign already released")
	}
	if sent < MinPledge {
		panic("pledge below minimum 0.001 GNOT")
	}
	if sent > MaxPledge {
		panic("pledge above maximum")
	}
	if len(pledgesOf(id)) >= MaxPledgesPerCamp {
		panic("too many pledges for this campaign")
	}
	pledges = append(pledges, &PledgeRecord{CampaignID: id, Backer: caller, Amount: sent})
	c.Raised += sent
}

// releaseOn pays the creator the full raised amount once the deadline has
// passed and the goal was reached. Returns the amount paid.
func releaseOn(cur realm, caller address, id int, now int64) int64 {
	c := getCampaign(id)
	if c == nil {
		panic("campaign not found")
	}
	if c.Cancelled {
		panic("campaign was cancelled")
	}
	if c.Released {
		panic("campaign already released")
	}
	if now < c.Deadline {
		panic("deadline has not passed yet")
	}
	if c.Raised < c.Goal {
		panic("goal was not reached")
	}
	realmAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(realmAddr, DenomUgnot) < c.Raised {
		panic("realm balance below raised amount")
	}
	c.Released = true
	b.SendCoins(realmAddr, c.Creator, chain.NewCoins(chain.NewCoin(DenomUgnot, c.Raised)))
	return c.Raised
}

// refundOn returns a backer's unrefunded pledges once the deadline has
// passed and the goal was missed. Returns the amount refunded.
func refundOn(cur realm, caller address, id int, now int64) int64 {
	c := getCampaign(id)
	if c == nil {
		panic("campaign not found")
	}
	if c.Cancelled {
		panic("campaign was cancelled")
	}
	if now < c.Deadline {
		panic("deadline has not passed yet")
	}
	if c.Raised >= c.Goal {
		panic("goal was reached; no refunds")
	}
	amount := unrefundedOf(id, caller)
	if amount <= 0 {
		panic("nothing to refund")
	}
	realmAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(realmAddr, DenomUgnot) < amount {
		panic("realm balance below refund amount")
	}
	// Mark refunded before sending.
	for _, p := range pledges {
		if p.CampaignID == id && p.Backer == caller && !p.Refunded {
			p.Refunded = true
		}
	}
	b.SendCoins(realmAddr, caller, chain.NewCoins(chain.NewCoin(DenomUgnot, amount)))
	return amount
}

// cancelOn removes a campaign that has no pledges yet. Creator only.
func cancelOn(caller address, id int, now int64) {
	c := getCampaign(id)
	if c == nil {
		panic("campaign not found")
	}
	if c.Creator != caller {
		panic("only the creator can cancel")
	}
	if c.Raised > 0 {
		panic("cannot cancel a campaign that has pledges")
	}
	if now >= c.Deadline {
		panic("campaign deadline has passed")
	}
	c.Cancelled = true
}

// CreateCampaign opens a new crowdfunding campaign.
// goal is in ugnot (1 GNOT = 1,000,000 ugnot), deadline is unix seconds.
// Returns the new campaign ID.
func CreateCampaign(cur realm, title, desc string, goal, deadline int64) int {
	if !cur.Previous().IsUserCall() {
		panic("only user call accepted")
	}
	return createCampaign(cur.Previous().Address(), title, desc, goal, deadline, nowUnix())
}

// Pledge backs a campaign with the ugnot sent with this call
// (send coins with -send, e.g. -send 2000000ugnot).
func Pledge(cur realm, campaignID int) {
	if !cur.Previous().IsUserCall() {
		panic("only user call accepted")
	}
	sent := unsafe.OriginSend().AmountOf(DenomUgnot)
	pledgeOn(cur.Previous().Address(), sent, campaignID, nowUnix())
}

// Release pays the creator after a successful campaign's deadline.
// Anyone may call it. Returns the amount paid to the creator.
func Release(cur realm, campaignID int) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only user call accepted")
	}
	return releaseOn(cur, cur.Previous().Address(), campaignID, nowUnix())
}

// ClaimRefund returns your pledges after a failed campaign's deadline.
// Returns the amount refunded.
func ClaimRefund(cur realm, campaignID int) int64 {
	if !cur.Previous().IsUserCall() {
		panic("only user call accepted")
	}
	return refundOn(cur, cur.Previous().Address(), campaignID, nowUnix())
}

// CancelCampaign cancels your own campaign before its deadline.
// Only allowed while it has no pledges.
func CancelCampaign(cur realm, campaignID int) {
	if !cur.Previous().IsUserCall() {
		panic("only user call accepted")
	}
	cancelOn(cur.Previous().Address(), campaignID, nowUnix())
}

// NumCampaigns returns how many campaigns exist.
func NumCampaigns() int {
	return len(campaigns)
}

// CampaignTitle returns a campaign's title, or "" if not found.
func CampaignTitle(id int) string {
	if c := getCampaign(id); c != nil {
		return c.Title
	}
	return ""
}

// CampaignGoal returns a campaign's goal in ugnot, or 0 if not found.
func CampaignGoal(id int) int64 {
	if c := getCampaign(id); c != nil {
		return c.Goal
	}
	return 0
}

// CampaignRaised returns a campaign's raised amount in ugnot, or 0.
func CampaignRaised(id int) int64 {
	if c := getCampaign(id); c != nil {
		return c.Raised
	}
	return 0
}

// CampaignDeadline returns a campaign's deadline (unix seconds), or 0.
func CampaignDeadline(id int) int64 {
	if c := getCampaign(id); c != nil {
		return c.Deadline
	}
	return 0
}

// CampaignCreator returns a campaign's creator address, or "".
func CampaignCreator(id int) string {
	if c := getCampaign(id); c != nil {
		return c.Creator.String()
	}
	return ""
}

// CampaignStatus returns a campaign's status: cancelled, released, funded,
// open, failed — or "not found".
func CampaignStatus(id int) string {
	c := getCampaign(id)
	if c == nil {
		return "not found"
	}
	return statusOf(c, nowUnix())
}

// PledgeOf returns a backer's total unrefunded pledge in a campaign.
func PledgeOf(id int, backer address) int64 {
	return unrefundedOf(id, backer)
}

// TotalRaised returns the sum of all pledges across all campaigns.
func TotalRaised() int64 {
	var sum int64
	for _, p := range pledges {
		sum += p.Amount
	}
	return sum
}
