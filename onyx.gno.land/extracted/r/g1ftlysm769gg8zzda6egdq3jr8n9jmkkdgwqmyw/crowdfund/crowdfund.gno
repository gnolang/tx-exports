// Package crowdfund is an all-or-nothing crowdfunding realm for native GNOT.
//
// Anyone can create a campaign with a goal (in ugnot) and a duration (in
// seconds). Contributors send ugnot with the Contribute call. After the
// deadline:
//   - goal reached: only the campaign owner can Withdraw the raised funds;
//   - goal missed: every contributor can Refund their own contribution.
//
// Business rules are deliberately small and explicit; review them before
// deploying anything that holds real funds.
package crowdfund

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
)

const (
	denom             = "ugnot"
	ugnotPerGnot      = 1000000
	minDurationSecs   = 60
	maxDurationSecs   = 90 * 24 * 60 * 60
	maxTitleLen       = 80
	maxDescriptionLen = 500
	listLimit         = 20
)

// Panic messages. Kept as constants so tests and clients can match them.
const (
	errTitle            = "title must be 1-80 printable characters"
	errDescription      = "description must be at most 500 characters, no control characters"
	errGoal             = "goal must be greater than zero"
	errDuration         = "duration must be between 60 seconds and 90 days"
	errNotUserCall      = "only direct user calls (maketx call) are accepted"
	errPayment          = "send exactly one coin denomination: ugnot, amount greater than zero"
	errUnknown          = "unknown campaign"
	errClosed           = "campaign is closed to contributions"
	errNotOwner         = "only the campaign owner can withdraw"
	errStillActive      = "campaign deadline has not passed yet"
	errAlreadyWithdrawn = "funds were already withdrawn"
	errGoalNotMet       = "goal was not reached"
	errGoalMet          = "goal was reached, refunds are not available"
	errNothingToRefund  = "nothing to refund for this caller"
)

// Campaign is one crowdfunding campaign.
type Campaign struct {
	id            int
	owner         address
	title         string
	description   string
	goal          int64 // ugnot
	deadline      int64 // unix seconds, block time
	raised        int64 // ugnot, total ever contributed
	withdrawn     bool
	contributors  int
	contributions avl.Tree // contributor address string -> int64 ugnot still refundable
}

// campaigns[i] has id i+1.
var campaigns []*Campaign

// CreateCampaign opens a new campaign owned by the caller and returns its id.
// goal is in ugnot (1 GNOT = 1,000,000 ugnot); durationSecs is the funding window.
func CreateCampaign(cur realm, title, description string, goal, durationSecs int64) int {
	title = strings.TrimSpace(title)
	if title == "" || len(title) > maxTitleLen || !cleanText(title, false) {
		panic(errTitle)
	}
	if len(description) > maxDescriptionLen || !cleanText(description, true) {
		panic(errDescription)
	}
	if goal <= 0 {
		panic(errGoal)
	}
	if durationSecs < minDurationSecs || durationSecs > maxDurationSecs {
		panic(errDuration)
	}

	id := len(campaigns) + 1
	campaigns = append(campaigns, &Campaign{
		id:          id,
		owner:       cur.Previous().Address(),
		title:       title,
		description: description,
		goal:        goal,
		deadline:    time.Now().Unix() + durationSecs,
	})
	return id
}

// Contribute adds the ugnot attached to this call to campaign id.
func Contribute(cur realm, id int) {
	// These two checks must stay together. unsafe.OriginSend() describes coins
	// attached to the transaction, which reached this realm only when the caller
	// is a plain user account; an intermediate realm or a `maketx run` script
	// could otherwise spend them elsewhere and still look like a payment here.
	if !cur.Previous().IsUserCall() {
		panic(errNotUserCall)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(denom) <= 0 {
		panic(errPayment)
	}
	amount := sent.AmountOf(denom)

	c := mustGet(id)
	if time.Now().Unix() >= c.deadline {
		panic(errClosed)
	}

	key := cur.Previous().Address().String()
	previous := int64(0)
	if v := c.contributions.Get(key); v != nil {
		previous = v.(int64)
	}
	if previous == 0 {
		c.contributors++
	}
	c.contributions.Set(key, previous+amount)
	c.raised += amount
}

// Withdraw pays the raised funds to the owner once the deadline has passed
// and the goal was reached.
func Withdraw(cur realm, id int) {
	c := mustGet(id)
	if cur.Previous().Address() != c.owner {
		panic(errNotOwner)
	}
	if time.Now().Unix() < c.deadline {
		panic(errStillActive)
	}
	if c.withdrawn {
		panic(errAlreadyWithdrawn)
	}
	if c.raised < c.goal {
		panic(errGoalNotMet)
	}

	c.withdrawn = true // effects before the transfer
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), c.owner, chain.NewCoins(chain.NewCoin(denom, c.raised)))
}

// Refund returns the caller's contribution once the deadline has passed and
// the goal was missed.
func Refund(cur realm, id int) {
	c := mustGet(id)
	if time.Now().Unix() < c.deadline {
		panic(errStillActive)
	}
	if c.raised >= c.goal {
		panic(errGoalMet)
	}

	who := cur.Previous().Address()
	key := who.String()
	v := c.contributions.Get(key)
	if v == nil || v.(int64) <= 0 {
		panic(errNothingToRefund)
	}
	amount := v.(int64)

	c.contributions.Set(key, int64(0)) // effects before the transfer
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), who, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// CampaignCount returns how many campaigns exist.
func CampaignCount() int {
	return len(campaigns)
}

// CampaignJSON returns campaign id as a JSON object string (read-only).
func CampaignJSON(id int) string {
	return mustGet(id).json(time.Now().Unix())
}

// ListJSON returns the newest campaigns (at most 20) as a JSON array string.
func ListJSON() string {
	now := time.Now().Unix()
	out := "["
	shown := 0
	for i := len(campaigns) - 1; i >= 0 && shown < listLimit; i-- {
		if shown > 0 {
			out += ","
		}
		out += campaigns[i].json(now)
		shown++
	}
	return out + "]"
}

// Render shows the campaign list at the root path and one campaign at "<id>".
func Render(path string) string {
	if path == "" {
		return renderList()
	}
	id, err := strconv.Atoi(path)
	if err != nil || id < 1 || id > len(campaigns) {
		return "# Campaign not found\n\nUse a numeric campaign id, for example `:1`.\n"
	}
	return renderCampaign(campaigns[id-1])
}

// ---- internals ----------------------------------------------------------

func mustGet(id int) *Campaign {
	if id < 1 || id > len(campaigns) {
		panic(errUnknown)
	}
	return campaigns[id-1]
}

func (c *Campaign) status(now int64) string {
	switch {
	case c.withdrawn:
		return "withdrawn"
	case now < c.deadline:
		return "active"
	case c.raised >= c.goal:
		return "succeeded"
	default:
		return "failed"
	}
}

func (c *Campaign) percent() int64 {
	return c.raised * 100 / c.goal
}

func (c *Campaign) json(now int64) string {
	remaining := c.deadline - now
	if remaining < 0 {
		remaining = 0
	}
	return "{" +
		`"id":` + strconv.Itoa(c.id) + "," +
		`"owner":` + jsonString(c.owner.String()) + "," +
		`"title":` + jsonString(c.title) + "," +
		`"description":` + jsonString(c.description) + "," +
		`"goal":` + strconv.FormatInt(c.goal, 10) + "," +
		`"raised":` + strconv.FormatInt(c.raised, 10) + "," +
		`"contributors":` + strconv.Itoa(c.contributors) + "," +
		`"deadline":` + strconv.FormatInt(c.deadline, 10) + "," +
		`"secondsRemaining":` + strconv.FormatInt(remaining, 10) + "," +
		`"status":` + jsonString(c.status(now)) +
		"}"
}

func renderList() string {
	out := "# Crowdfunding\n\n"
	if len(campaigns) == 0 {
		return out + "No campaigns yet.\n"
	}
	now := time.Now().Unix()
	shown := 0
	for i := len(campaigns) - 1; i >= 0 && shown < listLimit; i-- {
		c := campaigns[i]
		out += "- **#" + strconv.Itoa(c.id) + "** " + c.title +
			" - " + c.status(now) + ", " +
			formatGnot(c.raised) + " of " + formatGnot(c.goal) + " GNOT\n"
		shown++
	}
	return out
}

func renderCampaign(c *Campaign) string {
	now := time.Now().Unix()
	pct := c.percent()
	filled := int(pct / 5)
	if filled > 20 {
		filled = 20
	}
	out := "# " + c.title + "\n\n"
	if c.description != "" {
		out += c.description + "\n\n"
	}
	out += "**Status:** " + c.status(now) + "\n\n"
	out += "`" + strings.Repeat("#", filled) + strings.Repeat("-", 20-filled) + "` " +
		strconv.FormatInt(pct, 10) + "%\n\n"
	out += "- Raised: " + formatGnot(c.raised) + " GNOT\n"
	out += "- Goal: " + formatGnot(c.goal) + " GNOT\n"
	out += "- Contributors: " + strconv.Itoa(c.contributors) + "\n"
	out += "- Owner: " + c.owner.String() + "\n"
	if now < c.deadline {
		out += "- Time left: " + strconv.FormatInt(c.deadline-now, 10) + " seconds\n"
	} else {
		out += "- Deadline passed\n"
	}
	return out
}

// formatGnot renders an ugnot amount as GNOT with up to 6 decimals.
func formatGnot(ugnot int64) string {
	whole := ugnot / ugnotPerGnot
	frac := ugnot % ugnotPerGnot
	out := strconv.FormatInt(whole, 10)
	if frac == 0 {
		return out
	}
	digits := strconv.FormatInt(frac, 10)
	digits = strings.Repeat("0", 6-len(digits)) + digits
	return out + "." + strings.TrimRight(digits, "0")
}

// cleanText rejects control characters (and DEL), optionally allowing newlines
// and tabs, so values can be embedded in JSON and Markdown safely.
func cleanText(s string, allowWhitespace bool) bool {
	for i := 0; i < len(s); i++ {
		b := s[i]
		if b == '\n' || b == '\t' {
			if !allowWhitespace {
				return false
			}
			continue
		}
		if b < 0x20 || b == 0x7f {
			return false
		}
	}
	return true
}

// jsonString quotes s as a JSON string. Input has already passed cleanText.
func jsonString(s string) string {
	out := `"`
	for i := 0; i < len(s); i++ {
		switch b := s[i]; b {
		case '"':
			out += `\"`
		case '\\':
			out += `\\`
		case '\n':
			out += `\n`
		case '\t':
			out += `\t`
		default:
			out += s[i : i+1] // copy the raw byte so multi-byte UTF-8 stays intact
		}
	}
	return out + `"`
}
