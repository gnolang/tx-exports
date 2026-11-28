// Package bagiduit is a Gno.land realm for split payment links and
// simple campaign escrow, denominated in ugnot.
//
// A split is a reusable payment link: anyone pays it with ugnot attached
// and the amount is distributed instantly to the configured recipients
// by basis points (dust goes to the first recipient). A campaign is a
// one-shot escrow with a target and a block-height deadline: if the
// target is reached, anyone can finalize it and the collected total is
// distributed pro-rata; if the deadline passes below target, every
// contributor pulls their own contribution back in full.
//
// The realm holds campaign escrow at its own package address and never
// holds split payments (pass-through). All state transitions that move
// coins update bookkeeping before sending (checks-effects-interactions).
package bagiduit

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// denom is the only coin this realm accepts and pays out.
const denom = "ugnot"

// Split is a reusable payment link with a fixed recipient share table.
type Split struct {
	Title         string
	Creator       address
	Recipients    []address
	Bps           []int64
	TotalReceived int64
	PaymentCount  int64
}

// Campaign is a one-shot escrow: target + deadline, then finalize or refund.
type Campaign struct {
	Title            string
	Creator          address
	Target           int64 // ugnot
	Deadline         int64 // chain height
	Recipients       []address
	Bps              []int64
	TotalContributed int64
	Finalized        bool
	Contributions    map[address]int64
}

var (
	nextSplitID    uint64
	nextCampaignID uint64

	splits      = make(map[uint64]*Split)
	splitIDs    []uint64
	campaigns   = make(map[uint64]*Campaign)
	campaignIDs []uint64
)

// ---------------------------------------------------------------------------
// Splits
// ---------------------------------------------------------------------------

// CreateSplit creates a payment link. recipients and bps are parallel
// comma-separated lists (g1 addresses / basis points); bps must sum to
// exactly 10000 and every entry must be > 0.
func CreateSplit(cur realm, title string, recipients string, bps string) uint64 {
	title = strings.TrimSpace(title)
	if title == "" {
		panic("title required")
	}
	recs, shares := parseShares(recipients, bps)

	id := nextSplitID
	nextSplitID++
	splits[id] = &Split{
		Title:      title,
		Creator:    cur.Previous().Address(),
		Recipients: recs,
		Bps:        shares,
	}
	splitIDs = append(splitIDs, id)
	return id
}

// Pay pays split id with the ugnot attached to the call and distributes
// it instantly: floor(amount*bps/10000) per recipient, dust to the
// first recipient. The split never holds funds.
func Pay(cur realm, id uint64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can pay")
	}
	s, ok := splits[id]
	if !ok {
		panic("split not found")
	}
	amount := unsafe.OriginSend().AmountOf(denom)
	if amount <= 0 {
		panic("no ugnot sent with call")
	}

	// Effects before interactions.
	s.TotalReceived += amount
	s.PaymentCount++
	distribute(cur, s.Recipients, s.Bps, amount)
}

// ---------------------------------------------------------------------------
// Campaigns
// ---------------------------------------------------------------------------

// CreateCampaign creates an escrow campaign that ends durationBlocks
// from the current chain height. Shares follow the same rules as splits.
func CreateCampaign(cur realm, title string, targetUgnot int64, durationBlocks int64, recipients string, bps string) uint64 {
	title = strings.TrimSpace(title)
	if title == "" {
		panic("title required")
	}
	if targetUgnot <= 0 {
		panic("target must be > 0")
	}
	if durationBlocks <= 0 {
		panic("duration must be > 0")
	}
	recs, shares := parseShares(recipients, bps)

	id := nextCampaignID
	nextCampaignID++
	campaigns[id] = &Campaign{
		Title:         title,
		Creator:       cur.Previous().Address(),
		Target:        targetUgnot,
		Deadline:      runtime.ChainHeight() + durationBlocks,
		Recipients:    recs,
		Bps:           shares,
		Contributions: make(map[address]int64),
	}
	campaignIDs = append(campaignIDs, id)
	return id
}

// Contribute adds the ugnot attached to the call to campaign id's
// escrow. The coins stay at the realm address until Finalize or Refund.
func Contribute(cur realm, id uint64) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can contribute")
	}
	c, ok := campaigns[id]
	if !ok {
		panic("campaign not found")
	}
	if c.Finalized {
		panic("campaign already finalized")
	}
	if runtime.ChainHeight() > c.Deadline {
		panic("campaign past deadline")
	}
	amount := unsafe.OriginSend().AmountOf(denom)
	if amount <= 0 {
		panic("no ugnot sent with call")
	}

	contributor := cur.Previous().Address()
	c.Contributions[contributor] += amount
	c.TotalContributed += amount
}

// Finalize distributes the full collected total of campaign id pro-rata
// (dust to the first recipient). Anyone may call it once the target is
// reached. A finalized campaign is terminal.
func Finalize(cur realm, id uint64) {
	c, ok := campaigns[id]
	if !ok {
		panic("campaign not found")
	}
	if c.Finalized {
		panic("campaign already finalized")
	}
	if c.TotalContributed < c.Target {
		panic("target not reached")
	}

	// Effects before interactions.
	c.Finalized = true
	distribute(cur, c.Recipients, c.Bps, c.TotalContributed)
}

// Refund lets a contributor of campaign id pull back exactly their own
// contribution, once the deadline has passed below target. Pull
// pattern: the balance is zeroed before any coin moves, so a second
// refund always panics.
func Refund(cur realm, id uint64) {
	c, ok := campaigns[id]
	if !ok {
		panic("campaign not found")
	}
	if c.Finalized {
		panic("campaign already finalized")
	}
	if runtime.ChainHeight() <= c.Deadline {
		panic("deadline not passed yet")
	}
	if c.TotalContributed >= c.Target {
		panic("target reached; campaign is not refundable")
	}

	contributor := cur.Previous().Address()
	amount := c.Contributions[contributor]
	if amount <= 0 {
		panic("nothing to refund")
	}

	// Effects before interactions.
	c.Contributions[contributor] = 0
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), contributor, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// ---------------------------------------------------------------------------
// Read helpers
// ---------------------------------------------------------------------------

// SplitCount returns how many splits have ever been created.
func SplitCount() int {
	return len(splitIDs)
}

// CampaignCount returns how many campaigns have ever been created.
func CampaignCount() int {
	return len(campaignIDs)
}

// ContributionOf returns addr's recorded contribution to campaign id.
func ContributionOf(id uint64, addr string) int64 {
	c, ok := campaigns[id]
	if !ok {
		return 0
	}
	return c.Contributions[address(addr)]
}

// CampaignStatus reports "open", "finalized" or "refundable".
func CampaignStatus(id uint64) string {
	c, ok := campaigns[id]
	if !ok {
		return ""
	}
	return campaignStatus(c)
}

func campaignStatus(c *Campaign) string {
	switch {
	case c.Finalized:
		return "finalized"
	case runtime.ChainHeight() > c.Deadline && c.TotalContributed < c.Target:
		return "refundable"
	default:
		return "open"
	}
}

// ---------------------------------------------------------------------------
// Render
// ---------------------------------------------------------------------------

// Render serves the public page: "" is the index of all splits and
// campaigns; "split/<id>" and "campaign/<id>" are detail pages.
func Render(path string) string {
	if path == "" {
		return renderIndex()
	}
	parts := strings.Split(path, "/")
	if len(parts) == 2 {
		n, err := strconv.ParseUint(parts[1], 10, 64)
		if err == nil {
			switch parts[0] {
			case "split":
				if s, ok := splits[n]; ok {
					return renderSplit(n, s)
				}
			case "campaign":
				if c, ok := campaigns[n]; ok {
					return renderCampaign(n, c)
				}
			}
		}
	}
	return "# BagiDuit\n\nNot found.\n"
}

func renderIndex() string {
	var sb strings.Builder
	sb.WriteString("# BagiDuit — split payment links & campaign escrow\n\n")
	sb.WriteString("Amounts are in ugnot (1 GNOT = 1000000 ugnot).\n\n")

	sb.WriteString("## Splits\n\n")
	if len(splitIDs) == 0 {
		sb.WriteString("No splits yet.\n\n")
	}
	for _, id := range splitIDs {
		s := splits[id]
		sb.WriteString("- [Split " + strconv.FormatUint(id, 10) + ": " + sanitize(s.Title) +
			"](/r/" + realmPath() + ":split/" + strconv.FormatUint(id, 10) + ") — received " +
			strconv.FormatInt(s.TotalReceived, 10) + " ugnot in " +
			strconv.FormatInt(s.PaymentCount, 10) + " payments\n")
	}

	sb.WriteString("\n## Campaigns\n\n")
	if len(campaignIDs) == 0 {
		sb.WriteString("No campaigns yet.\n\n")
	}
	for _, id := range campaignIDs {
		c := campaigns[id]
		sb.WriteString("- [Campaign " + strconv.FormatUint(id, 10) + ": " + sanitize(c.Title) +
			"](/r/" + realmPath() + ":campaign/" + strconv.FormatUint(id, 10) + ") — " +
			strconv.FormatInt(c.TotalContributed, 10) + " / " + strconv.FormatInt(c.Target, 10) +
			" ugnot, status: " + campaignStatus(c) + "\n")
	}
	return sb.String()
}

func renderSplit(id uint64, s *Split) string {
	var sb strings.Builder
	sb.WriteString("# Split " + strconv.FormatUint(id, 10) + ": " + sanitize(s.Title) + "\n\n")
	sb.WriteString("- Creator: " + s.Creator.String() + "\n")
	sb.WriteString("- Total received: " + strconv.FormatInt(s.TotalReceived, 10) + " ugnot\n")
	sb.WriteString("- Payments: " + strconv.FormatInt(s.PaymentCount, 10) + "\n\n")
	sb.WriteString("## Recipients\n\n")
	for i := range s.Recipients {
		sb.WriteString("- " + s.Recipients[i].String() + " — " + strconv.FormatInt(s.Bps[i], 10) + " bps\n")
	}
	return sb.String()
}

func renderCampaign(id uint64, c *Campaign) string {
	var sb strings.Builder
	sb.WriteString("# Campaign " + strconv.FormatUint(id, 10) + ": " + sanitize(c.Title) + "\n\n")
	sb.WriteString("- Creator: " + c.Creator.String() + "\n")
	sb.WriteString("- Target: " + strconv.FormatInt(c.Target, 10) + " ugnot\n")
	sb.WriteString("- Collected: " + strconv.FormatInt(c.TotalContributed, 10) + " ugnot\n")
	sb.WriteString("- Deadline (block height): " + strconv.FormatInt(c.Deadline, 10) + "\n")
	sb.WriteString("- Status: " + campaignStatus(c) + "\n")
	sb.WriteString("- Contributors: " + strconv.Itoa(len(c.Contributions)) + "\n\n")
	sb.WriteString("## Recipients\n\n")
	for i := range c.Recipients {
		sb.WriteString("- " + c.Recipients[i].String() + " — " + strconv.FormatInt(c.Bps[i], 10) + " bps\n")
	}
	return sb.String()
}

// ---------------------------------------------------------------------------
// Internals
// ---------------------------------------------------------------------------

// distribute sends total ugnot from the realm address to recipients by
// shares: floor(total*bps/10000) for recipients after the first, and
// the remainder (its floor share plus all rounding dust) to the first
// recipient, so the amounts always add up to exactly total.
func distribute(cur realm, recipients []address, bps []int64, total int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	from := cur.Address()

	sent := int64(0)
	for i := 1; i < len(recipients); i++ {
		amt := total * bps[i] / 10000
		if amt > 0 {
			b.SendCoins(from, recipients[i], chain.NewCoins(chain.NewCoin(denom, amt)))
			sent += amt
		}
	}
	if first := total - sent; first > 0 {
		b.SendCoins(from, recipients[0], chain.NewCoins(chain.NewCoin(denom, first)))
	}
}

// parseShares validates the parallel CSV lists used by splits and
// campaigns and returns them in typed form.
func parseShares(recipientsCSV, bpsCSV string) ([]address, []int64) {
	rparts := strings.Split(recipientsCSV, ",")
	bparts := strings.Split(bpsCSV, ",")
	if len(rparts) != len(bparts) {
		panic("recipients and bps lists must have the same length")
	}
	if len(rparts) > 10 {
		panic("at most 10 recipients")
	}

	recipients := make([]address, len(rparts))
	bps := make([]int64, len(bparts))
	sum := int64(0)
	for i := range rparts {
		a := strings.TrimSpace(rparts[i])
		if !isValidAddress(a) {
			panic("invalid recipient address: " + a)
		}
		recipients[i] = address(a)

		v, err := strconv.ParseInt(strings.TrimSpace(bparts[i]), 10, 64)
		if err != nil {
			panic("invalid bps value: " + bparts[i])
		}
		if v <= 0 {
			panic("every bps must be > 0")
		}
		bps[i] = v
		sum += v
	}
	if sum != 10000 {
		panic("bps must sum to exactly 10000")
	}
	return recipients, bps
}

// isValidAddress checks the bech32 shape of a g1 address (prefix,
// length, charset). The bank keeper rejects anything malformed again
// at send time, so this is a fail-fast convenience, not the only gate.
func isValidAddress(s string) bool {
	if len(s) < 38 || len(s) > 46 {
		return false
	}
	if !strings.HasPrefix(s, "g1") {
		return false
	}
	const charset = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
	for _, c := range s[2:] {
		if !strings.ContainsRune(charset, c) {
			return false
		}
	}
	return true
}

// sanitize flattens caller-supplied text for safe markdown rendering.
func sanitize(s string) string {
	r := strings.NewReplacer(
		"\n", " ",
		"\r", " ",
		"[", "(",
		"]", ")",
	)
	return r.Replace(s)
}

// realmPath returns this realm's path without the leading domain, for
// gnoweb links in Render output.
func realmPath() string {
	// PkgPath is "gno.land/r/<addr>/bagiduit"; gnoweb routes start
	// after the domain.
	p := unsafe.CurrentRealm().PkgPath()
	if i := strings.Index(p, "/"); i >= 0 {
		return p[i+1:]
	}
	return p
}
