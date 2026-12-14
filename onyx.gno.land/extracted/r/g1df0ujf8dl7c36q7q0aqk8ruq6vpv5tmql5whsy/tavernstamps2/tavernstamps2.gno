// Package tavernstamps is TavernStamps: on-chain loyalty stamp cards for
// small local shops ("shop") and other micro-merchants.
//
// A merchant registers a shop with a reward, a stamp target (e.g. 10) and
// a cooldown between stamps (e.g. 1 hour). Customers join the shop's card.
// Only the merchant can stamp a customer's card (no self-stamping), the
// cooldown is enforced on-chain, and reaching the target lets the customer
// redeem the reward, which resets the card and records the redemption.
//
// Caller identity uses the Gno v1.8 crossing-function pattern: every
// state-changing function takes `cur realm` first and reads the direct
// caller via cur.Previous().Address(), requiring a direct user call.
package tavernstamps2

import (
	"chain"
	"strconv"
	"strings"
	"time"
)

const (
	maxNameLen       = 60
	maxRewardLen     = 80
	minStampsNeeded  = 1
	maxStampsNeeded  = 100
	maxCooldownSecs  = 30 * 24 * 3600 // 30 days
	maxActivityLog   = 50
	leaderboardLimit = 10
)

// Shop is one registered shop and its loyalty program.
type Shop struct {
	ID              int
	Owner           address
	Name            string
	Reward          string
	StampsNeeded    int
	CooldownSeconds int64
	Customers       int
	TotalStamps     int
	TotalRedeemed   int
	CreatedAt       int64
	Paused          bool
	Staff           map[string]bool
}

// Card is one customer's stamp card at one shop.
type Card struct {
	ShopID        int
	Customer      address
	Stamps        int
	TotalRedeemed int
	LastStampAt   int64
	JoinedAt      int64
}

var (
	shops       []*Shop
	cards       = map[string]*Card{}
	cardOrder   []*Card
	activityLog []string
	nextID      = 1
)

// ---- crossing functions (state-changing, called directly by users) ----

// RegisterShop creates a loyalty program owned by the caller.
// Returns the new shop ID.
func RegisterShop(cur realm, name, reward string, stampsNeeded int, cooldownSeconds int64) int {
	owner := mustUserCaller(cur)
	name = strings.TrimSpace(name)
	reward = strings.TrimSpace(reward)
	if len(name) == 0 || len(name) > maxNameLen {
		panic("tavernstamps: name must be 1-60 characters")
	}
	if len(reward) == 0 || len(reward) > maxRewardLen {
		panic("tavernstamps: reward must be 1-80 characters")
	}
	if stampsNeeded < minStampsNeeded || stampsNeeded > maxStampsNeeded {
		panic("tavernstamps: stampsNeeded must be 1-100")
	}
	if cooldownSeconds < 0 || cooldownSeconds > maxCooldownSecs {
		panic("tavernstamps: cooldownSeconds must be 0-2592000")
	}
	w := &Shop{
		ID:              nextID,
		Owner:           owner,
		Name:            name,
		Reward:          reward,
		StampsNeeded:    stampsNeeded,
		CooldownSeconds: cooldownSeconds,
		CreatedAt:       time.Now().Unix(),
		Staff:           map[string]bool{},
	}
	nextID++
	shops = append(shops, w)
	logActivity("Shop #" + strconv.Itoa(w.ID) + " registered: " + w.Name)
	chain.Emit("ShopRegistered",
		"id", strconv.Itoa(w.ID),
		"owner", owner.String(),
		"name", w.Name,
		"stampsNeeded", strconv.Itoa(stampsNeeded),
		"cooldownSeconds", strconv.FormatInt(cooldownSeconds, 10),
	)
	return w.ID
}

// JoinShop gives the caller a fresh stamp card at a shop.
func JoinShop(cur realm, shopID int) {
	customer := mustUserCaller(cur)
	w := mustShop(shopID)
	if w.Paused {
		panic("tavernstamps: program is paused")
	}
	if customer == w.Owner {
		panic("tavernstamps: merchant cannot join their own shop")
	}
	key := cardKey(shopID, customer)
	if _, exists := cards[key]; exists {
		panic("tavernstamps: already joined this shop")
	}
	c := &Card{
		ShopID:   shopID,
		Customer: customer,
		JoinedAt: time.Now().Unix(),
	}
	cards[key] = c
	cardOrder = append(cardOrder, c)
	w.Customers++
	logActivity(customer.String() + " joined shop #" + strconv.Itoa(shopID))
	chain.Emit("CardJoined",
		"shopID", strconv.Itoa(shopID),
		"customer", customer.String(),
	)
}

// GiveStamp adds one stamp to a customer's card. Only the shop's
// merchant may call it, never for themselves, and the per-card cooldown
// is enforced against block time. Returns the card's new stamp count.
func GiveStamp(cur realm, shopID int, customer address) int {
	caller := mustUserCaller(cur)
	w := mustShop(shopID)
	if w.Paused {
		panic("tavernstamps: program is paused")
	}
	if caller != w.Owner && !w.Staff[caller.String()] {
		panic("tavernstamps: only the merchant or staff can give stamps")
	}
	if customer == w.Owner {
		panic("tavernstamps: merchant cannot stamp themselves")
	}
	c, exists := cards[cardKey(shopID, customer)]
	if !exists {
		panic("tavernstamps: customer has not joined this shop")
	}
	if c.Stamps >= w.StampsNeeded {
		panic("tavernstamps: card is full, customer must redeem first")
	}
	now := time.Now().Unix()
	if c.LastStampAt > 0 && now-c.LastStampAt < w.CooldownSeconds {
		panic("tavernstamps: cooldown not elapsed, retry in " +
			strconv.FormatInt(w.CooldownSeconds-(now-c.LastStampAt), 10) + " seconds")
	}
	c.Stamps++
	c.LastStampAt = now
	w.TotalStamps++
	logActivity("Stamp " + strconv.Itoa(c.Stamps) + "/" + strconv.Itoa(w.StampsNeeded) +
		" for " + customer.String() + " at " + w.Name)
	chain.Emit("StampGiven",
		"shopID", strconv.Itoa(shopID),
		"customer", customer.String(),
		"stamps", strconv.Itoa(c.Stamps),
		"stampsNeeded", strconv.Itoa(w.StampsNeeded),
	)
	return c.Stamps
}

// ---- merchant controls (v2) ----

// SetPaused pauses or resumes a program. Paused programs reject new
// joins and stamps; customers can still redeem a full card.
func SetPaused(cur realm, shopID int, paused bool) {
	caller := mustUserCaller(cur)
	w := mustShop(shopID)
	if caller != w.Owner {
		panic("tavernstamps: only the merchant can pause or resume")
	}
	w.Paused = paused
	logActivity(w.Name + " program paused=" + strconv.FormatBool(paused))
	chain.Emit("ProgramPaused", "shopID", strconv.Itoa(shopID), "paused", strconv.FormatBool(paused))
}

// UpdateProgram changes reward, stamp target and cooldown. Existing
// cards keep their stamps; a lowered target can make a card redeemable.
func UpdateProgram(cur realm, shopID int, reward string, stampsNeeded int, cooldownSeconds int64) {
	caller := mustUserCaller(cur)
	w := mustShop(shopID)
	if caller != w.Owner {
		panic("tavernstamps: only the merchant can update the program")
	}
	reward = strings.TrimSpace(reward)
	if len(reward) == 0 || len(reward) > maxRewardLen {
		panic("tavernstamps: reward must be 1-80 characters")
	}
	if stampsNeeded < minStampsNeeded || stampsNeeded > maxStampsNeeded {
		panic("tavernstamps: stampsNeeded must be 1-100")
	}
	if cooldownSeconds < 0 || cooldownSeconds > maxCooldownSecs {
		panic("tavernstamps: cooldownSeconds must be 0-2592000")
	}
	w.Reward = reward
	w.StampsNeeded = stampsNeeded
	w.CooldownSeconds = cooldownSeconds
	logActivity(w.Name + " program updated: " + reward)
	chain.Emit("ProgramUpdated", "shopID", strconv.Itoa(shopID), "reward", reward,
		"stampsNeeded", strconv.Itoa(stampsNeeded),
		"cooldownSeconds", strconv.FormatInt(cooldownSeconds, 10))
}

// AddStamper delegates stamping to a staff address without giving away
// shop ownership. Staff can stamp but cannot pause, update or delegate.
func AddStamper(cur realm, shopID int, staff address) {
	caller := mustUserCaller(cur)
	w := mustShop(shopID)
	if caller != w.Owner {
		panic("tavernstamps: only the merchant can add staff")
	}
	if staff == w.Owner {
		panic("tavernstamps: merchant is already a stamper")
	}
	if w.Staff == nil {
		w.Staff = map[string]bool{}
	}
	w.Staff[staff.String()] = true
	logActivity("Staff stamper added at " + w.Name + ": " + staff.String())
	chain.Emit("StamperAdded", "shopID", strconv.Itoa(shopID), "staff", staff.String())
}

// RemoveStamper revokes a staff stamper immediately.
func RemoveStamper(cur realm, shopID int, staff address) {
	caller := mustUserCaller(cur)
	w := mustShop(shopID)
	if caller != w.Owner {
		panic("tavernstamps: only the merchant can remove staff")
	}
	delete(w.Staff, staff.String())
	logActivity("Staff stamper removed at " + w.Name + ": " + staff.String())
	chain.Emit("StamperRemoved", "shopID", strconv.Itoa(shopID), "staff", staff.String())
}

// IsStamper reports whether an address may stamp at a shop.
func IsStamper(shopID int, who address) bool {
	for _, w := range shops {
		if w.ID == shopID {
			return who == w.Owner || w.Staff[who.String()]
		}
	}
	return false
}

// IsPaused reports whether a program is paused.
func IsPaused(shopID int) bool {
	for _, w := range shops {
		if w.ID == shopID {
			return w.Paused
		}
	}
	return false
}

// Redeem claims the reward once the caller's card is full. The card
// resets to zero stamps and redemption counters increase. Returns the
// reward description.
func Redeem(cur realm, shopID int) string {
	customer := mustUserCaller(cur)
	w := mustShop(shopID)
	c, exists := cards[cardKey(shopID, customer)]
	if !exists {
		panic("tavernstamps: customer has not joined this shop")
	}
	if c.Stamps < w.StampsNeeded {
		panic("tavernstamps: not enough stamps yet (" + strconv.Itoa(c.Stamps) +
			"/" + strconv.Itoa(w.StampsNeeded) + ")")
	}
	c.Stamps = 0
	c.TotalRedeemed++
	w.TotalRedeemed++
	logActivity(customer.String() + " redeemed \"" + w.Reward + "\" at " + w.Name)
	chain.Emit("RewardRedeemed",
		"shopID", strconv.Itoa(shopID),
		"customer", customer.String(),
		"reward", w.Reward,
		"totalRedeemed", strconv.Itoa(c.TotalRedeemed),
	)
	return w.Reward
}

// ---- read-only getters (vm/qeval friendly) ----

func ShopCount() int { return len(shops) }

func CardCount() int { return len(cardOrder) }

// StampsOf returns a customer's current stamp count at a shop, or -1
// if they have no card there.
func StampsOf(shopID int, customer address) int {
	c, exists := cards[cardKey(shopID, customer)]
	if !exists {
		return -1
	}
	return c.Stamps
}

// ---- internals ----

func mustUserCaller(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("tavernstamps: direct user call required")
	}
	return prev.Address()
}

func mustShop(id int) *Shop {
	for _, w := range shops {
		if w.ID == id {
			return w
		}
	}
	panic("tavernstamps: shop not found")
}

func cardKey(shopID int, customer address) string {
	return strconv.Itoa(shopID) + ":" + customer.String()
}

func logActivity(entry string) {
	activityLog = append(activityLog, entry)
	if len(activityLog) > maxActivityLog {
		activityLog = activityLog[len(activityLog)-maxActivityLog:]
	}
}

// mdSafe strips characters that would break Render tables/headings.
func mdSafe(s string) string {
	r := strings.NewReplacer("|", "/", "\n", " ", "\r", " ", "#", "")
	return r.Replace(s)
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) > 14 {
		return s[:8] + "..." + s[len(s)-4:]
	}
	return s
}

func stampBar(stamps, needed int) string {
	if needed <= 0 {
		return ""
	}
	filled := stamps
	if filled > needed {
		filled = needed
	}
	return strings.Repeat("●", filled) + strings.Repeat("○", needed-filled)
}

// ---- Render: gnoweb Markdown UI ----

// Render serves: "" (home + leaderboards), "shop/<id>",
// "card/<shopID>/<address>", "leaderboard".
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case path == "" || path == "/":
		return renderHome()
	case parts[0] == "leaderboard":
		return renderLeaderboards()
	case parts[0] == "shop" && len(parts) == 2:
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# TavernStamps\n\nInvalid shop id."
		}
		return renderShop(id)
	case parts[0] == "card" && len(parts) == 3:
		id, err := strconv.Atoi(parts[1])
		if err != nil {
			return "# TavernStamps\n\nInvalid shop id."
		}
		return renderCard(id, address(parts[2]))
	default:
		return "# TavernStamps\n\nUnknown path. Try the home page, `leaderboard`, `shop/<id>` or `card/<shopID>/<address>`."
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# TavernStamps\n\n")
	b.WriteString("On-chain loyalty stamp cards for small local shops. " +
		"Merchants stamp, customers collect, rewards are redeemed — " +
		"every rule below is enforced by this realm, not by trust.\n\n")
	b.WriteString("- Shops registered: **" + strconv.Itoa(len(shops)) + "**\n")
	b.WriteString("- Customer cards: **" + strconv.Itoa(len(cardOrder)) + "**\n\n")

	b.WriteString("## Shops\n\n")
	if len(shops) == 0 {
		b.WriteString("_No shop yet. Be the first: call `RegisterShop(name, reward, stampsNeeded, cooldownSeconds)`._\n\n")
	} else {
		b.WriteString("| # | Shop | Reward | Stamps needed | Cooldown | Customers | Stamps given | Redeemed |\n")
		b.WriteString("|---|---|---|---|---|---|---|---|\n")
		for _, w := range shops {
			b.WriteString("| " + strconv.Itoa(w.ID) +
				" | " + mdSafe(w.Name) +
				" | " + mdSafe(w.Reward) +
				" | " + strconv.Itoa(w.StampsNeeded) +
				" | " + strconv.FormatInt(w.CooldownSeconds, 10) + "s" +
				" | " + strconv.Itoa(w.Customers) +
				" | " + strconv.Itoa(w.TotalStamps) +
				" | " + strconv.Itoa(w.TotalRedeemed) + " |\n")
		}
		b.WriteString("\nView one shop at path `shop/<id>`, a card at `card/<shopID>/<address>`.\n\n")
	}

	b.WriteString(renderLeaderboards())

	b.WriteString("## How it works\n\n")
	b.WriteString("1. Merchant: `RegisterShop(\"Morning Brew\", \"Free coffee\", 10, 3600)`\n")
	b.WriteString("2. Customer: `JoinShop(1)`\n")
	b.WriteString("3. Merchant stamps after each purchase: `GiveStamp(1, \"g1...customer\")` (cooldown enforced)\n")
	b.WriteString("4. Full card? Customer calls `Redeem(1)` — card resets, redemption is recorded on-chain.\n\n")

	if len(activityLog) > 0 {
		b.WriteString("## Recent activity\n\n")
		for i := len(activityLog) - 1; i >= 0; i-- {
			b.WriteString("- " + mdSafe(activityLog[i]) + "\n")
		}
	}
	return b.String()
}

func renderShop(id int) string {
	for _, w := range shops {
		if w.ID != id {
			continue
		}
		var b strings.Builder
		b.WriteString("# " + mdSafe(w.Name) + "\n\n")
		b.WriteString("- Shop ID: **" + strconv.Itoa(w.ID) + "**\n")
		b.WriteString("- Merchant: `" + w.Owner.String() + "`\n")
		b.WriteString("- Reward: **" + mdSafe(w.Reward) + "**\n")
		if w.Paused {
			b.WriteString("- Status: **paused** (joins and stamps are closed, redemption still works)\n")
		} else {
			b.WriteString("- Status: **open**\n")
		}
		b.WriteString("- Stamps needed: **" + strconv.Itoa(w.StampsNeeded) + "**\n")
		b.WriteString("- Cooldown between stamps: **" + strconv.FormatInt(w.CooldownSeconds, 10) + " seconds**\n")
		b.WriteString("- Customers: **" + strconv.Itoa(w.Customers) + "** · Stamps given: **" +
			strconv.Itoa(w.TotalStamps) + "** · Rewards redeemed: **" + strconv.Itoa(w.TotalRedeemed) + "**\n\n")
		b.WriteString("## Customer cards\n\n")
		found := false
		for _, c := range cardOrder {
			if c.ShopID != id {
				continue
			}
			found = true
			b.WriteString("- `" + shortAddr(c.Customer) + "` " +
				stampBar(c.Stamps, w.StampsNeeded) + " " +
				strconv.Itoa(c.Stamps) + "/" + strconv.Itoa(w.StampsNeeded) +
				" · redeemed " + strconv.Itoa(c.TotalRedeemed) + "x\n")
		}
		if !found {
			b.WriteString("_No customers yet. Join with `JoinShop(" + strconv.Itoa(id) + ")`._\n")
		}
		return b.String()
	}
	return "# TavernStamps\n\nShop #" + strconv.Itoa(id) + " not found."
}

func renderCard(shopID int, customer address) string {
	var w *Shop
	for _, x := range shops {
		if x.ID == shopID {
			w = x
		}
	}
	if w == nil {
		return "# TavernStamps\n\nShop #" + strconv.Itoa(shopID) + " not found."
	}
	c, exists := cards[cardKey(shopID, customer)]
	if !exists {
		return "# " + mdSafe(w.Name) + "\n\n`" + customer.String() +
			"` has no card here yet. Join with `JoinShop(" + strconv.Itoa(shopID) + ")`."
	}
	var b strings.Builder
	b.WriteString("# Stamp card — " + mdSafe(w.Name) + "\n\n")
	b.WriteString("- Customer: `" + customer.String() + "`\n")
	b.WriteString("- Progress: " + stampBar(c.Stamps, w.StampsNeeded) + " **" +
		strconv.Itoa(c.Stamps) + "/" + strconv.Itoa(w.StampsNeeded) + "**\n")
	b.WriteString("- Reward: **" + mdSafe(w.Reward) + "**\n")
	b.WriteString("- Times redeemed: **" + strconv.Itoa(c.TotalRedeemed) + "**\n")
	if c.Stamps >= w.StampsNeeded {
		b.WriteString("\n**Card full!** Call `Redeem(" + strconv.Itoa(shopID) + ")` to claim your reward.\n")
	}
	return b.String()
}

func renderLeaderboards() string {
	var b strings.Builder
	b.WriteString("## Leaderboard — most active shops\n\n")
	if len(shops) == 0 {
		b.WriteString("_No shops yet._\n\n")
	} else {
		sorted := make([]*Shop, len(shops))
		copy(sorted, shops)
		for i := 0; i < len(sorted); i++ {
			for j := i + 1; j < len(sorted); j++ {
				if sorted[j].TotalStamps > sorted[i].TotalStamps ||
					(sorted[j].TotalStamps == sorted[i].TotalStamps && sorted[j].ID < sorted[i].ID) {
					sorted[i], sorted[j] = sorted[j], sorted[i]
				}
			}
		}
		b.WriteString("| Rank | Shop | Stamps given | Redeemed | Customers |\n|---|---|---|---|---|\n")
		for i, w := range sorted {
			if i >= leaderboardLimit {
				break
			}
			b.WriteString("| " + strconv.Itoa(i+1) + " | " + mdSafe(w.Name) +
				" | " + strconv.Itoa(w.TotalStamps) +
				" | " + strconv.Itoa(w.TotalRedeemed) +
				" | " + strconv.Itoa(w.Customers) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Leaderboard — top redeemers\n\n")
	// Aggregate redemptions per customer across all shops.
	type agg struct {
		addr  address
		total int
	}
	var aggs []*agg
	byAddr := map[string]*agg{}
	for _, c := range cardOrder {
		if c.TotalRedeemed == 0 {
			continue
		}
		a, ok := byAddr[c.Customer.String()]
		if !ok {
			a = &agg{addr: c.Customer}
			byAddr[c.Customer.String()] = a
			aggs = append(aggs, a)
		}
		a.total += c.TotalRedeemed
	}
	if len(aggs) == 0 {
		b.WriteString("_No redemptions yet._\n\n")
		return b.String()
	}
	for i := 0; i < len(aggs); i++ {
		for j := i + 1; j < len(aggs); j++ {
			if aggs[j].total > aggs[i].total {
				aggs[i], aggs[j] = aggs[j], aggs[i]
			}
		}
	}
	b.WriteString("| Rank | Customer | Rewards redeemed |\n|---|---|---|\n")
	for i, a := range aggs {
		if i >= leaderboardLimit {
			break
		}
		b.WriteString("| " + strconv.Itoa(i+1) + " | `" + shortAddr(a.addr) +
			"` | " + strconv.Itoa(a.total) + " |\n")
	}
	b.WriteString("\n")
	return b.String()
}
