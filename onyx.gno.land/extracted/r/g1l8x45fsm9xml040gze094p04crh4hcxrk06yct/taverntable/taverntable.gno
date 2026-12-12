// Package taverntable is TavernTable: a community menu board that lives
// entirely in one Gno realm.
//
// Anyone can add a local food or drink spot, list menu items with their
// prices, and let the community keep those prices honest: other people
// verify a price that is still right, or report it stale when it is not.
// Every price carries a freshness score, and spots are ranked by how
// fresh and well-verified their menus are.
//
// Prices here are data, never money. The realm holds no coins, takes no
// payments, and has no admin keys: the only privileged actions are
// updating a price you posted (or that was posted on your spot).
package taverntable

import (
	"chain"
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
)

// Validation limits. They keep state small, rendering predictable, and
// spam expensive relative to the value of a single entry.
const (
	maxNameLen     = 64
	maxAreaLen     = 48
	maxCategoryLen = 32
	maxNoteLen     = 160
	maxPrice       = 1000000000000 // 1e12, in whole currency units
)

// Spot is one local place: a warung, cafe, bakery, night-market stall...
type Spot struct {
	ID            uint64
	Name          string
	Area          string
	Category      string
	Note          string
	Creator       address
	CreatedHeight int64
	ItemIDs       []uint64
}

// Item is one menu entry on a spot, with a community-checked price.
type Item struct {
	ID            uint64
	SpotID        uint64
	Name          string
	Price         int64 // whole units of Currency, e.g. 15000 for IDR 15,000
	Currency      string
	Creator       address
	Version       uint64 // bumps on every price update
	Verifications int    // for the current Version only
	StaleReports  int    // for the current Version only
	PriceChanges  int    // lifetime count of price updates
	CreatedHeight int64
	UpdatedHeight int64 // height of the current price version
	TotalVerified int   // lifetime verifications across all versions
	TotalStale    int   // lifetime stale reports across all versions
}

var (
	spots []*Spot
	items []*Item

	// One vote per address per price version. The version is part of the
	// key, so a price update naturally opens a fresh round of voting
	// while the old keys stay as an audit trail.
	verifiedBy = map[string]bool{}
	staleBy    = map[string]bool{}

	totalVerifications int
	totalStaleReports  int
)

// AddSpot registers a new spot and returns its ID (IDs start at 1).
// The same name in the same area (case-insensitive) is rejected so the
// board does not fill with duplicates of one place.
func AddSpot(cur realm, name, area, category, note string) uint64 {
	caller := cur.Previous().Address()
	name = cleanField(name, "name", 2, maxNameLen)
	area = cleanField(area, "area", 2, maxAreaLen)
	category = cleanField(category, "category", 2, maxCategoryLen)
	note = strings.TrimSpace(note)
	if len(note) > maxNoteLen {
		panic("note too long")
	}
	for _, s := range spots {
		if norm(s.Name) == norm(name) && norm(s.Area) == norm(area) {
			panic("spot already exists in this area")
		}
	}
	spot := &Spot{
		ID:            uint64(len(spots)) + 1,
		Name:          name,
		Area:          area,
		Category:      category,
		Note:          note,
		Creator:       caller,
		CreatedHeight: runtime.ChainHeight(),
	}
	spots = append(spots, spot)
	chain.Emit("SpotAdded",
		"spotID", u64(spot.ID),
		"name", name,
		"area", area,
		"creator", caller.String(),
	)
	return spot.ID
}

// AddItem adds a menu item with a price to an existing spot and returns
// the item ID. Anyone may add an item to any spot (menus are community
// knowledge); the item creator and the spot creator can update its price.
func AddItem(cur realm, spotID uint64, name string, price int64, currency string) uint64 {
	caller := cur.Previous().Address()
	spot := mustSpot(spotID)
	name = cleanField(name, "item name", 2, maxNameLen)
	checkPrice(price)
	currency = cleanCurrency(currency)
	for _, id := range spot.ItemIDs {
		if norm(items[id-1].Name) == norm(name) {
			panic("item already on this spot's menu")
		}
	}
	height := runtime.ChainHeight()
	item := &Item{
		ID:            uint64(len(items)) + 1,
		SpotID:        spotID,
		Name:          name,
		Price:         price,
		Currency:      currency,
		Creator:       caller,
		Version:       1,
		CreatedHeight: height,
		UpdatedHeight: height,
	}
	items = append(items, item)
	spot.ItemIDs = append(spot.ItemIDs, item.ID)
	chain.Emit("ItemAdded",
		"itemID", u64(item.ID),
		"spotID", u64(spotID),
		"name", name,
		"price", strconv.FormatInt(price, 10),
		"currency", currency,
		"creator", caller.String(),
	)
	return item.ID
}

// VerifyPrice records that the caller checked this item's current price
// in person and it is still right. One verification per address per
// price version; you cannot verify your own item, and you cannot verify
// a price you already reported stale in this version.
func VerifyPrice(cur realm, itemID uint64) {
	caller := cur.Previous().Address()
	item := mustItem(itemID)
	if caller == item.Creator {
		panic("you cannot verify your own item")
	}
	key := voteKey(item, caller)
	if verifiedBy[key] {
		panic("already verified this price version")
	}
	if staleBy[key] {
		panic("you reported this price stale; wait for an update")
	}
	verifiedBy[key] = true
	item.Verifications++
	item.TotalVerified++
	totalVerifications++
	chain.Emit("PriceVerified",
		"itemID", u64(itemID),
		"version", u64(item.Version),
		"verifier", caller.String(),
	)
}

// ReportStale records that the caller found this item's current price
// wrong (changed, item gone, spot closed...). One report per address
// per price version; the item creator cannot report their own item.
func ReportStale(cur realm, itemID uint64) {
	caller := cur.Previous().Address()
	item := mustItem(itemID)
	if caller == item.Creator {
		panic("you cannot report your own item stale")
	}
	key := voteKey(item, caller)
	if staleBy[key] {
		panic("already reported this price version stale")
	}
	if verifiedBy[key] {
		panic("you verified this price; you cannot also report it stale")
	}
	staleBy[key] = true
	item.StaleReports++
	item.TotalStale++
	totalStaleReports++
	chain.Emit("PriceReportedStale",
		"itemID", u64(itemID),
		"version", u64(item.Version),
		"reporter", caller.String(),
	)
}

// UpdatePrice sets a new price for an item. Only the item creator or the
// spot creator may do this. The version bumps and the verification /
// stale counts for the new version start from zero, so a changed price
// has to earn the community's trust again.
func UpdatePrice(cur realm, itemID uint64, newPrice int64) {
	caller := cur.Previous().Address()
	item := mustItem(itemID)
	spot := mustSpot(item.SpotID)
	if caller != item.Creator && caller != spot.Creator {
		panic("only the item creator or spot creator can update the price")
	}
	checkPrice(newPrice)
	if newPrice == item.Price {
		panic("new price is the same as the current price")
	}
	oldPrice := item.Price
	item.Price = newPrice
	item.Version++
	item.Verifications = 0
	item.StaleReports = 0
	item.PriceChanges++
	item.UpdatedHeight = runtime.ChainHeight()
	chain.Emit("PriceUpdated",
		"itemID", u64(itemID),
		"oldPrice", strconv.FormatInt(oldPrice, 10),
		"newPrice", strconv.FormatInt(newPrice, 10),
		"currency", item.Currency,
		"version", u64(item.Version),
		"updater", caller.String(),
	)
}

// Freshness scores how trustworthy an item's current price is:
// +10 per verification, -15 per stale report, plus a small recency
// bonus that decays as the price version ages on chain.
func Freshness(itemID uint64) int {
	return itemScore(mustItem(itemID))
}

func itemScore(item *Item) int {
	score := item.Verifications*10 - item.StaleReports*15
	age := runtime.ChainHeight() - item.UpdatedHeight
	switch {
	case age < 10000:
		score += 10
	case age < 50000:
		score += 5
	case age < 200000:
		score += 2
	}
	return score
}

// spotScore ranks spots: the sum of item freshness, plus a small bonus
// per listed item so a fuller menu edges out an equally fresh short one.
func spotScore(spot *Spot) int {
	score := len(spot.ItemIDs) * 2
	for _, id := range spot.ItemIDs {
		score += itemScore(items[id-1])
	}
	return score
}

func spotVerifications(spot *Spot) int {
	n := 0
	for _, id := range spot.ItemIDs {
		n += items[id-1].Verifications
	}
	return n
}

// rankedSpots returns spots best-first: score, then verifications,
// then lowest ID (oldest first) as a stable tiebreak.
func rankedSpots() []*Spot {
	ranked := make([]*Spot, len(spots))
	copy(ranked, spots)
	for i := 1; i < len(ranked); i++ {
		for j := i; j > 0 && spotLess(ranked[j], ranked[j-1]); j-- {
			ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
		}
	}
	return ranked
}

// spotLess reports whether a should rank ahead of b.
func spotLess(a, b *Spot) bool {
	sa, sb := spotScore(a), spotScore(b)
	if sa != sb {
		return sa > sb
	}
	va, vb := spotVerifications(a), spotVerifications(b)
	if va != vb {
		return va > vb
	}
	return a.ID < b.ID
}

// SpotCount returns how many spots are on the board.
func SpotCount() uint64 { return uint64(len(spots)) }

// ItemCount returns how many menu items are on the board.
func ItemCount() uint64 { return uint64(len(items)) }

// Stats is a one-line summary of the whole board, handy from the CLI.
func Stats() string {
	return "spots=" + u64(uint64(len(spots))) +
		" items=" + u64(uint64(len(items))) +
		" verifications=" + strconv.Itoa(totalVerifications) +
		" staleReports=" + strconv.Itoa(totalStaleReports)
}

// TopSpots lists the best-ranked spots, one per line.
func TopSpots(limit int) string {
	if limit <= 0 {
		limit = 10
	}
	ranked := rankedSpots()
	out := ""
	for i, s := range ranked {
		if i >= limit {
			break
		}
		out += "#" + strconv.Itoa(i+1) + " " + s.Name + " (" + s.Area + ")" +
			" score=" + strconv.Itoa(spotScore(s)) +
			" items=" + strconv.Itoa(len(s.ItemIDs)) +
			" verifications=" + strconv.Itoa(spotVerifications(s)) + "\n"
	}
	if out == "" {
		return "no spots yet\n"
	}
	return out
}

// SpotInfo describes one spot and its menu in plain text.
func SpotInfo(spotID uint64) string {
	spot := mustSpot(spotID)
	out := "Spot #" + u64(spot.ID) + ": " + spot.Name + "\n" +
		"Area: " + spot.Area + " | Category: " + spot.Category + "\n" +
		"Creator: " + spot.Creator.String() + "\n" +
		"Score: " + strconv.Itoa(spotScore(spot)) + "\n"
	if spot.Note != "" {
		out += "Note: " + spot.Note + "\n"
	}
	if len(spot.ItemIDs) == 0 {
		out += "Menu: (empty)\n"
	}
	for _, id := range spot.ItemIDs {
		out += "  " + itemLine(items[id-1]) + "\n"
	}
	return out
}

// ItemInfo describes one menu item in plain text.
func ItemInfo(itemID uint64) string {
	item := mustItem(itemID)
	spot := mustSpot(item.SpotID)
	return "Item #" + u64(item.ID) + ": " + item.Name + " @ " + spot.Name + " (" + spot.Area + ")\n" +
		"Price: " + formatPrice(item.Price, item.Currency) +
		" (version " + u64(item.Version) + ", " + strconv.Itoa(item.PriceChanges) + " changes)\n" +
		"Verifications: " + strconv.Itoa(item.Verifications) +
		" | Stale reports: " + strconv.Itoa(item.StaleReports) +
		" | Freshness: " + strconv.Itoa(itemScore(item)) + "\n" +
		"Creator: " + item.Creator.String() + "\n"
}

func itemLine(item *Item) string {
	return "#" + u64(item.ID) + " " + item.Name + " — " +
		formatPrice(item.Price, item.Currency) +
		" (✓" + strconv.Itoa(item.Verifications) +
		" ⚠" + strconv.Itoa(item.StaleReports) +
		" freshness " + strconv.Itoa(itemScore(item)) + ")"
}

// Render serves the board as Markdown for gnoweb.
//   - ""         home: stats, top spots, newest spots, how to join in
//   - "spot/<id>" one spot with its full menu
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "spot/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "spot/"), 10, 64)
		if err != nil || id == 0 || id > uint64(len(spots)) {
			return "# TavernTable\n\nNo such spot. [Back to the board](.)\n"
		}
		return renderSpot(spots[id-1])
	}
	return "# TavernTable\n\nUnknown page `" + sanitize.InlineText(path) +
		"`. [Back to the board](.)\n"
}

func renderHome() string {
	out := "# 🍺 TavernTable\n\n" +
		"A community menu board: local spots, real menu prices, and " +
		"neighbours who verify them. Prices are data, never money — " +
		"this realm holds no coins.\n\n" +
		"**" + u64(uint64(len(spots))) + " spots · " +
		u64(uint64(len(items))) + " menu items · " +
		strconv.Itoa(totalVerifications) + " price verifications · " +
		strconv.Itoa(totalStaleReports) + " stale reports**\n\n"

	if len(spots) == 0 {
		out += "The board is empty. Be the first to pin a spot on it " +
			"with `AddSpot` from the Actions tab.\n\n"
	} else {
		out += "## 🏆 Freshest spots\n\n" +
			"| # | Spot | Area | Category | Items | ✓ Verified | Score |\n" +
			"|---|------|------|----------|-------|-----------|-------|\n"
		ranked := rankedSpots()
		for i, s := range ranked {
			if i >= 10 {
				break
			}
			out += "| " + strconv.Itoa(i+1) +
				" | [" + sanitize.TableCell(s.Name) + "](:spot/" + u64(s.ID) + ")" +
				" | " + sanitize.TableCell(s.Area) +
				" | " + sanitize.TableCell(s.Category) +
				" | " + strconv.Itoa(len(s.ItemIDs)) +
				" | " + strconv.Itoa(spotVerifications(s)) +
				" | " + strconv.Itoa(spotScore(s)) + " |\n"
		}
		out += "\n## 🆕 Newest spots\n\n"
		shown := 0
		for i := len(spots) - 1; i >= 0 && shown < 5; i-- {
			s := spots[i]
			out += "- [" + sanitize.InlineText(s.Name) + "](:spot/" + u64(s.ID) + ") — " +
				sanitize.InlineText(s.Area) + " · " + sanitize.InlineText(s.Category) + "\n"
			shown++
		}
		out += "\n"
	}

	out += "## How it works\n\n" +
		"1. **Add a spot** you love (`AddSpot`) and its menu (`AddItem`).\n" +
		"2. **Verify prices** you checked in person (`VerifyPrice`) — " +
		"one vote per person per price version, never on your own item.\n" +
		"3. **Report stale prices** (`ReportStale`) when a price changed.\n" +
		"4. The spot or item creator **updates the price** (`UpdatePrice`); " +
		"the new version starts unverified and earns trust again.\n\n" +
		"Freshness = 10 × verifications − 15 × stale reports + a recency " +
		"bonus that decays as a price version ages.\n\n" +
		"## Try it from the CLI\n\n" +
		"```sh\n" +
		"gnokey maketx call -pkgpath \"gno.land/r/<deployer>/taverntable\" \\\n" +
		"  -func AddSpot -args '\"Kedai Senja\"' -args '\"Kediri\"' \\\n" +
		"  -args '\"coffee\"' -args '\"best tubruk in town\"' \\\n" +
		"  -gas-fee 2000ugnot -gas-wanted 2000000 \\\n" +
		"  -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <your-key>\n" +
		"```\n"
	return out
}

func renderSpot(spot *Spot) string {
	out := "# " + sanitize.InlineText(spot.Name) + "\n\n" +
		"📍 " + sanitize.InlineText(spot.Area) +
		" · " + sanitize.InlineText(spot.Category) +
		" · score " + strconv.Itoa(spotScore(spot)) +
		" · added by `" + shortAddr(spot.Creator) + "`\n\n"
	if spot.Note != "" {
		out += "> " + sanitize.InlineText(spot.Note) + "\n\n"
	}
	if len(spot.ItemIDs) == 0 {
		out += "No menu items yet. Add the first one with `AddItem` " +
			"from the Actions tab.\n\n"
	} else {
		out += "## Menu\n\n" +
			"| # | Item | Price | ✓ | ⚠ | Freshness | Version |\n" +
			"|---|------|-------|---|---|-----------|---------|\n"
		for _, id := range spot.ItemIDs {
			item := items[id-1]
			out += "| " + u64(item.ID) +
				" | " + sanitize.TableCell(item.Name) +
				" | " + formatPrice(item.Price, item.Currency) +
				" | " + strconv.Itoa(item.Verifications) +
				" | " + strconv.Itoa(item.StaleReports) +
				" | " + strconv.Itoa(itemScore(item)) +
				" | v" + u64(item.Version) + " |\n"
		}
		out += "\nChecked a price in person? `VerifyPrice(itemID)`. " +
			"Price changed? `ReportStale(itemID)`.\n\n"
	}
	out += "[← Back to the board](.)\n"
	return out
}

// --- helpers ---

func mustSpot(id uint64) *Spot {
	if id == 0 || id > uint64(len(spots)) {
		panic("spot not found")
	}
	return spots[id-1]
}

func mustItem(id uint64) *Item {
	if id == 0 || id > uint64(len(items)) {
		panic("item not found")
	}
	return items[id-1]
}

func cleanField(s, field string, min, max int) string {
	s = strings.TrimSpace(s)
	if len(s) < min {
		panic(field + " too short")
	}
	if len(s) > max {
		panic(field + " too long")
	}
	return s
}

func checkPrice(price int64) {
	if price <= 0 {
		panic("price must be positive")
	}
	if price > maxPrice {
		panic("price too large")
	}
}

func cleanCurrency(currency string) string {
	currency = strings.ToUpper(strings.TrimSpace(currency))
	if len(currency) != 3 {
		panic("currency must be a 3-letter code")
	}
	for i := 0; i < len(currency); i++ {
		if currency[i] < 'A' || currency[i] > 'Z' {
			panic("currency must be a 3-letter code")
		}
	}
	return currency
}

func norm(s string) string {
	return strings.ToLower(strings.TrimSpace(s))
}

func voteKey(item *Item, voter address) string {
	return u64(item.ID) + ":" + u64(item.Version) + ":" + voter.String()
}

func u64(n uint64) string {
	return strconv.FormatUint(n, 10)
}

// formatPrice renders whole-unit prices with thousands separators,
// e.g. formatPrice(15000, "IDR") == "IDR 15,000".
func formatPrice(price int64, currency string) string {
	digits := strconv.FormatInt(price, 10)
	out := ""
	for len(digits) > 3 {
		out = "," + digits[len(digits)-3:] + out
		digits = digits[:len(digits)-3]
	}
	return currency + " " + digits + out
}

func shortAddr(addr address) string {
	s := addr.String()
	if len(s) <= 16 {
		return s
	}
	return s[:10] + "..." + s[len(s)-4:]
}
