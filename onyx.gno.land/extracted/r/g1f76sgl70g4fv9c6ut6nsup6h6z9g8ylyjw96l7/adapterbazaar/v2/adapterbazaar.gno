// Package adapterbazaar is Adapter Bazaar: a marketplace realm for small
// AI adapters (LoRA-style add-ons that give a base model a new style or
// costume without retraining the big model).
//
// The adapter file itself stays off-chain. What lives on-chain is the
// part that needs trust: the SHA-256 hash of the file, its version
// history, the download/preview URLs, the price, the payment split
// (90% creator / 10% bazaar fee), who bought a licence, and buyer
// ratings. A buyer downloads the file from the creator's URL and checks
// it against the hash recorded here, so a swapped or corrupted file is
// detectable even if the hosting changes.
//
// Buy once: a purchase is a lifetime licence for that adapter,
// including later versions. The version bought is recorded for
// provenance. Each buyer holds exactly one rating, which they may
// change; ratings cannot be stacked by rating repeatedly. One rating
// per address is all a chain can enforce: a determined creator can
// still rate their own work from a second address, so treat ratings
// on free listings as a weak signal.
//
// Payments are exact: BuyAdapter requires precisely Price ugnot
// attached to a direct user call, so no overpayment can be stranded in
// the realm and no other denom can be trapped here. Prices are 0 (free)
// or a multiple of 10 ugnot, which makes the 90/10 split exact to the
// ugnot at every price. Coins sent to the realm address by plain bank
// transfer (not through BuyAdapter) can be rescued by the owner with
// SweepStuckCoins; sales settle atomically, so the realm never holds
// escrow.
package adapterbazaar

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
)

// Adapter is one AI adapter listed in the Bazaar.
// AdapterHash is the SHA-256 of the adapter file (64 hex chars).
// PreviewHash is the SHA-256 of the preview image or video, or empty.
// DownloadURL/PreviewURL are where the files are hosted (https only);
// the hashes above are what make those URLs trustworthy.
type Adapter struct {
	ID          int
	Creator     address
	Name        string
	BaseModel   string
	AdapterHash string
	PreviewHash string
	DownloadURL string
	PreviewURL  string
	Description string
	Price       int64 // in ugnot, 1 GNOT = 1000000 ugnot
	Version     int
	Sales       int
	RatingSum   int
	RatingCount int
	Active      bool
}

const (
	denom       = "ugnot"
	maxPrice    = 1000000000000 // 1,000,000 GNOT; keeps split math far from overflow
	maxNameLen  = 80
	maxModelLen = 64
	maxDescLen  = 500
	maxURLLen   = 300
	feePercent  = 10
	hashHexLen  = 64
	pageSize    = 20 // listings per Render page
	maxPageLen  = 50 // max items per ListAdaptersPage call
)

var (
	owner        address
	pendingOwner address
	adapters     []Adapter
	// purchases key is "adapterID:buyer" -> version bought (0 = none)
	purchases map[string]int
	// ratings key is "adapterID:buyer" -> stars given (0 = none)
	ratings map[string]int
	// versions key is "adapterID:version" -> adapter file hash
	versions map[string]string
	// lifetime counters, for indexers and usage reporting
	totalSales       int
	totalVolumeUgnot int64
)

func init(cur realm) {
	// The deployer becomes the bazaar owner (fee recipient). This is
	// the only moment cur.Previous() is the deployer. Under `gno test`
	// there is no deployer and owner stays empty; paid sales then fail
	// closed instead of sending the fee nowhere.
	owner = cur.Previous().Address()
	adapters = []Adapter{}
	purchases = make(map[string]int)
	ratings = make(map[string]int)
	versions = make(map[string]string)
}

// Owner returns the bazaar owner (the deployer), who receives the fee.
func Owner() address { return owner }

// PendingOwner returns the address that must call AcceptOwnership to
// complete an ownership transfer, or empty if none is pending.
func PendingOwner() address { return pendingOwner }

// Count returns how many adapters have ever been published.
func Count() int { return len(adapters) }

// Stats returns lifetime totals: listings, licences sold, and gross
// volume in ugnot.
func Stats() (listings int, sales int, volumeUgnot int64) {
	return len(adapters), totalSales, totalVolumeUgnot
}

func purchaseKey(id int, buyer address) string {
	return strconv.Itoa(id) + ":" + string(buyer)
}

func versionKey(id int, version int) string {
	return strconv.Itoa(id) + ":" + strconv.Itoa(version)
}

func isHash(s string) bool {
	if len(s) != hashHexLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F') {
			return false
		}
	}
	return true
}

// checkPrice enforces 0 (free) or a multiple of 10 ugnot, so the
// 90/10 split is exact at every price, never floored.
func checkPrice(price int64) {
	if price < 0 || price > maxPrice {
		panic("price out of range")
	}
	if price%10 != 0 {
		panic("price must be 0 (free) or a multiple of 10 ugnot, so the 90/10 split is exact")
	}
}

// checkURL allows empty, or an https URL with no characters that could
// break out of plain-text rendering.
func checkURL(u string) {
	if u == "" {
		return
	}
	if len(u) > maxURLLen || !strings.HasPrefix(u, "https://") || len(u) <= len("https://") {
		panic("URL must be empty or https://..., max 300 chars")
	}
	for _, r := range u {
		if r <= ' ' || r == '"' || r == '\'' || r == '`' || r == '<' || r == '>' || r == '\\' {
			panic("URL contains invalid characters")
		}
	}
}

func checkListing(name, baseModel, adapterHash, previewHash, description string, price int64) {
	if name == "" || len(name) > maxNameLen {
		panic("name required, max 80 chars")
	}
	if len(baseModel) > maxModelLen {
		panic("baseModel max 64 chars")
	}
	if !isHash(adapterHash) {
		panic("adapterHash must be SHA-256 of the file, 64 hex chars")
	}
	if previewHash != "" && !isHash(previewHash) {
		panic("previewHash must be empty or SHA-256, 64 hex chars")
	}
	if len(description) > maxDescLen {
		panic("description max 500 chars")
	}
	checkPrice(price)
}

// mustNoCoins rejects coins attached to a non-payable call, so nothing
// can be stranded in the realm by mistake.
func mustNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("do not attach coins to this call")
	}
}

// PublishAdapter creates a new listing and returns its ID (from 1).
// Price is in ugnot: 25000000 = 25 GNOT. Price 0 lists it free.
// After publishing, point buyers at the file with SetDownloadURL.
func PublishAdapter(cur realm, name, baseModel, adapterHash, previewHash, description string, price int64) int {
	mustNoCoins()
	checkListing(name, baseModel, adapterHash, previewHash, description, price)
	creator := cur.Previous().Address()
	id := len(adapters) + 1
	adapters = append(adapters, Adapter{
		ID: id, Creator: creator, Name: name,
		BaseModel: baseModel, AdapterHash: adapterHash,
		PreviewHash: previewHash, Description: description,
		Price: price, Version: 1, Active: true,
	})
	versions[versionKey(id, 1)] = adapterHash
	chain.Emit("AdapterPublished",
		"id", strconv.Itoa(id),
		"creator", string(creator),
		"price", strconv.FormatInt(price, 10))
	return id
}

// SetDownloadURL sets where buyers download the adapter file. Only the
// creator. The on-chain SHA-256 hash is what buyers verify against, so
// moving hosts later is safe: update the URL, the hash still pins the
// exact file.
func SetDownloadURL(cur realm, id int, url string) {
	mustNoCoins()
	a := getAdapterOrPanic(id)
	if cur.Previous().Address() != a.Creator {
		panic("only creator can set download URL")
	}
	checkURL(url)
	a.DownloadURL = url
	adapters[id-1] = a
	chain.Emit("DownloadURLSet", "id", strconv.Itoa(id))
}

// SetPreviewURL sets where the preview image/video is hosted. Only the
// creator; verify it against PreviewHash.
func SetPreviewURL(cur realm, id int, url string) {
	mustNoCoins()
	a := getAdapterOrPanic(id)
	if cur.Previous().Address() != a.Creator {
		panic("only creator can set preview URL")
	}
	checkURL(url)
	a.PreviewURL = url
	adapters[id-1] = a
	chain.Emit("PreviewURLSet", "id", strconv.Itoa(id))
}

// PublishVersion adds a new version of an adapter. Only its creator.
// newPrice < 0 keeps the current price. Existing buyers keep access:
// a purchase is a lifetime licence, including later versions. Works
// while deactivated, so a creator can prepare an update off-sale;
// every version's hash stays on record, so the file cannot be swapped
// silently.
func PublishVersion(cur realm, id int, newHash string, newPrice int64) {
	mustNoCoins()
	a := getAdapterOrPanic(id)
	if cur.Previous().Address() != a.Creator {
		panic("only creator can publish new version")
	}
	if !isHash(newHash) {
		panic("newHash must be SHA-256 of the file, 64 hex chars")
	}
	if newPrice >= 0 {
		checkPrice(newPrice)
	}
	a.Version++
	a.AdapterHash = newHash
	if newPrice >= 0 {
		a.Price = newPrice
	}
	adapters[id-1] = a
	versions[versionKey(id, a.Version)] = newHash
	chain.Emit("VersionPublished",
		"id", strconv.Itoa(id),
		"version", strconv.Itoa(a.Version))
}

// BuyAdapter buys a lifetime licence for an adapter. Attach exactly
// Price ugnot to the call (-send <price>ugnot). The realm splits it
// 90% to the creator and 10% to the bazaar owner in the same
// transaction. Buying twice is rejected; creators cannot buy their own.
func BuyAdapter(cur realm, id int) {
	// Payment safety: OriginSend reports the coins attached to the
	// original transaction. Only a direct user call guarantees that
	// envelope actually landed at this realm, so check that first,
	// before reading the amount.
	if !cur.Previous().IsUserCall() {
		panic("BuyAdapter must be called directly by a user")
	}
	caller := cur.Previous().Address()
	a := getAdapterOrPanic(id)
	if !a.Active {
		panic("adapter not active")
	}
	if caller == a.Creator {
		panic("creator cannot buy own adapter")
	}
	if purchases[purchaseKey(id, caller)] != 0 {
		panic("already purchased: licence is lifetime, including new versions")
	}
	sent := unsafe.OriginSend()
	if a.Price == 0 {
		if len(sent) != 0 {
			panic("this adapter is free: attach no coins")
		}
	} else if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != a.Price {
		panic("attach exactly the price in ugnot: " + strconv.FormatInt(a.Price, 10) + "ugnot")
	}
	if a.Price > 0 && owner == address("") {
		panic("bazaar owner not initialised")
	}

	// Effects before payment.
	purchases[purchaseKey(id, caller)] = a.Version
	a.Sales++
	adapters[id-1] = a
	totalSales++
	totalVolumeUgnot += a.Price
	chain.Emit("AdapterPurchased",
		"id", strconv.Itoa(id),
		"buyer", string(caller),
		"price", strconv.FormatInt(a.Price, 10),
		"version", strconv.Itoa(a.Version))

	if a.Price == 0 {
		return
	}
	fee := a.Price * feePercent / 100
	creatorShare := a.Price - fee
	feeTo := owner
	if feeTo == a.Creator {
		// Owner selling their own adapter: no fee to self.
		creatorShare = a.Price
		fee = 0
	}
	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if creatorShare > 0 {
		bk.SendCoins(cur.Address(), a.Creator, chain.NewCoins(chain.NewCoin(denom, creatorShare)))
	}
	if fee > 0 {
		bk.SendCoins(cur.Address(), feeTo, chain.NewCoins(chain.NewCoin(denom, fee)))
	}
}

// RateAdapter rates an adapter 1 to 5 stars. Only buyers can rate, and
// each buyer holds one rating: rating again changes it, it does not
// add another.
func RateAdapter(cur realm, id int, stars int) {
	mustNoCoins()
	caller := cur.Previous().Address()
	a := getAdapterOrPanic(id)
	if stars < 1 || stars > 5 {
		panic("stars must be 1 to 5")
	}
	key := purchaseKey(id, caller)
	if purchases[key] == 0 {
		panic("only buyers can rate")
	}
	if prev := ratings[key]; prev != 0 {
		a.RatingSum += stars - prev
	} else {
		a.RatingSum += stars
		a.RatingCount++
	}
	ratings[key] = stars
	adapters[id-1] = a
	chain.Emit("AdapterRated",
		"id", strconv.Itoa(id),
		"buyer", string(caller),
		"stars", strconv.Itoa(stars))
}

// HasAccess reports whether buyer holds a licence for the adapter.
// An off-chain download gate must derive the buyer address from a
// signed wallet request, never from a supplied parameter, or anyone
// could claim someone else's licence.
func HasAccess(id int, buyer address) bool {
	return purchases[purchaseKey(id, buyer)] != 0
}

// PurchasedVersion returns the version buyer purchased, or 0 if none.
func PurchasedVersion(id int, buyer address) int {
	return purchases[purchaseKey(id, buyer)]
}

// RatingOf returns the stars buyer gave the adapter, or 0 if none.
func RatingOf(id int, buyer address) int {
	return ratings[purchaseKey(id, buyer)]
}

// LicensesOf returns the adapter IDs buyer holds licences for.
func LicensesOf(buyer address) []int {
	out := []int{}
	for _, a := range adapters {
		if purchases[purchaseKey(a.ID, buyer)] != 0 {
			out = append(out, a.ID)
		}
	}
	return out
}

// GetAdapter returns one adapter by ID.
func GetAdapter(id int) Adapter { return getAdapterOrPanic(id) }

// ListAdapters returns a copy of every adapter, including deactivated
// ones. For large catalogues prefer ListAdaptersPage.
func ListAdapters() []Adapter {
	out := make([]Adapter, len(adapters))
	copy(out, adapters)
	return out
}

// ListAdaptersPage returns a bounded slice of the catalogue.
// offset is 0-based; limit is capped at 50.
func ListAdaptersPage(offset int, limit int) []Adapter {
	if offset < 0 {
		offset = 0
	}
	if limit < 1 || limit > maxPageLen {
		limit = maxPageLen
	}
	if offset >= len(adapters) {
		return []Adapter{}
	}
	end := offset + limit
	if end > len(adapters) {
		end = len(adapters)
	}
	out := make([]Adapter, end-offset)
	copy(out, adapters[offset:end])
	return out
}

// ListByCreator returns every adapter published by creator.
func ListByCreator(creator address) []Adapter {
	out := []Adapter{}
	for _, a := range adapters {
		if a.Creator == creator {
			out = append(out, a)
		}
	}
	return out
}

// VersionCount returns how many versions an adapter has.
func VersionCount(id int) int { return getAdapterOrPanic(id).Version }

// GetVersionHash returns the file hash recorded for a version, so a
// buyer can verify a download of any version, not just the latest.
func GetVersionHash(id int, version int) string {
	h := versions[versionKey(id, version)]
	if h == "" {
		panic("version not found")
	}
	return h
}

// Deactivate hides an adapter from sale. Only creator or owner.
// Existing licences and ratings are untouched.
func Deactivate(cur realm, id int) {
	mustNoCoins()
	a := getAdapterOrPanic(id)
	caller := cur.Previous().Address()
	if caller != a.Creator && caller != owner {
		panic("only creator or owner")
	}
	a.Active = false
	adapters[id-1] = a
}

// Reactivate puts a deactivated adapter back on sale.
func Reactivate(cur realm, id int) {
	mustNoCoins()
	a := getAdapterOrPanic(id)
	caller := cur.Previous().Address()
	if caller != a.Creator && caller != owner {
		panic("only creator or owner")
	}
	a.Active = true
	adapters[id-1] = a
}

// TransferOwnership starts a two-step handover: it records the pending
// owner, who must call AcceptOwnership to complete it. A typo'd
// address can never take the bazaar, because nobody can accept from
// an address they do not control. Calling again replaces the pending
// owner.
func TransferOwnership(cur realm, newOwner address) {
	mustNoCoins()
	if owner == address("") || cur.Previous().Address() != owner {
		panic("only owner")
	}
	if !newOwner.IsValid() {
		panic("invalid address")
	}
	pendingOwner = newOwner
	chain.Emit("OwnershipTransferStarted", "pendingOwner", string(newOwner))
}

// AcceptOwnership completes a pending ownership transfer. Only the
// pending owner can call it.
func AcceptOwnership(cur realm) {
	mustNoCoins()
	if pendingOwner == address("") || cur.Previous().Address() != pendingOwner {
		panic("no pending transfer for caller")
	}
	owner = pendingOwner
	pendingOwner = address("")
	chain.Emit("OwnershipTransferred", "owner", string(owner))
}

// SweepStuckCoins rescues coins sent to the realm address by plain
// bank transfer, outside BuyAdapter. Owner only. Sales settle
// atomically and the realm holds no escrow, so anything sitting in
// the realm balance arrived by mistake.
func SweepStuckCoins(cur realm) {
	mustNoCoins()
	if owner == address("") || cur.Previous().Address() != owner {
		panic("only owner")
	}
	balance := banker.NewReadonlyBanker().GetCoins(cur.Address())
	if len(balance) == 0 {
		panic("nothing to sweep")
	}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), owner, balance)
	chain.Emit("StuckCoinsSwept", "denoms", strconv.Itoa(len(balance)))
}

func getAdapterOrPanic(id int) Adapter {
	if id < 1 || id > len(adapters) {
		panic("adapter not found")
	}
	return adapters[id-1]
}

// avgRatingX10 returns the average rating times 10, so 45 means 4.5.
func avgRatingX10(a Adapter) int {
	if a.RatingCount == 0 {
		return 0
	}
	return a.RatingSum * 10 / a.RatingCount
}

// formatGNOT renders ugnot as a GNOT decimal, e.g. 25000000 -> "25",
// 1500000 -> "1.5".
func formatGNOT(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10)
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:] // zero-pad to 6
	for len(fs) > 0 && fs[len(fs)-1] == '0' {
		fs = fs[:len(fs)-1]
	}
	return strconv.FormatInt(whole, 10) + "." + fs
}

// escapeMD neutralises markdown in user-supplied text so a listing
// cannot inject headings, links, images or layout into the gnoweb
// page. Rune-safe: non-ASCII text (Hindi, emoji) passes through
// intact. Newlines become spaces, so no line-start construct (list,
// rule, heading) can be injected.
func escapeMD(s string) string {
	out := ""
	for _, r := range s {
		switch r {
		case '\n', '\r', '\t':
			out += " "
		case '\\', '`', '*', '_', '[', ']', '(', ')', '#', '<', '>', '|', '!', '~', '&':
			out += "\\" + string(r)
		default:
			out += string(r)
		}
	}
	return out
}

// stars renders an average rating (x10) as five stars, e.g. 45 ->
// "★★★★☆". No ratings yet renders as empty stars.
func stars(avgX10 int) string {
	full := (avgX10 + 5) / 10
	if full > 5 {
		full = 5
	}
	out := ""
	for i := 0; i < 5; i++ {
		if i < full {
			out += "★"
		} else {
			out += "☆"
		}
	}
	return out
}

func priceText(a Adapter) string {
	if a.Price == 0 {
		return "Free"
	}
	return formatGNOT(a.Price) + " GNOT"
}

func renderAdapter(a Adapter) string {
	avg := avgRatingX10(a)
	out := "### " + strconv.Itoa(a.ID) + ". " + escapeMD(a.Name) + "\n\n"
	if !a.Active {
		out += "> **Not currently for sale.** Existing licences still work.\n\n"
	}
	if a.Description != "" {
		out += escapeMD(a.Description) + "\n\n"
	}
	out += "| Price | Base model | Version | Sales | Rating |\n"
	out += "|---|---|---|---|---|\n"
	out += "| **" + priceText(a) + "** | " + escapeMD(a.BaseModel) +
		" | v" + strconv.Itoa(a.Version) +
		" | " + strconv.Itoa(a.Sales) +
		" | " + stars(avg) + " " + strconv.Itoa(avg/10) + "." + strconv.Itoa(avg%10) +
		" (" + strconv.Itoa(a.RatingCount) + ") |\n\n"
	out += "- Creator: `" + string(a.Creator) + "`\n"
	out += "- Adapter SHA-256: `" + a.AdapterHash + "`\n"
	if a.DownloadURL != "" {
		out += "- Download: " + escapeMD(a.DownloadURL) + "\n"
	}
	if a.PreviewHash != "" {
		out += "- Preview SHA-256: `" + a.PreviewHash + "`\n"
	}
	if a.PreviewURL != "" {
		out += "- Preview: " + escapeMD(a.PreviewURL) + "\n"
	}
	out += "\n**Buy it** (exact price attached, lifetime licence):\n\n"
	out += "```\nBuyAdapter(" + strconv.Itoa(a.ID) + ")"
	if a.Price > 0 {
		out += "  with -send " + strconv.FormatInt(a.Price, 10) + "ugnot"
	}
	out += "\n```\n\n---\n\n"
	return out
}

const logoURL = "https://raw.githubusercontent.com/Eren-dotcom/adapter-bazaar/main/logo.png"

func renderHeader() string {
	out := "![Adapter Bazaar logo](" + logoURL + ")\n\n"
	out += "# Adapter Bazaar\n\n"
	out += "**Buy once. Plug in anywhere.**\n\n"
	out += "Small AI adapters (LoRA-style add-ons) that give a base model a new style or costume, " +
		"without retraining the big model. The file stays off-chain where creators already host it; " +
		"the hash, the licence, and the payment live here on Gno.land.\n\n"
	return out
}

// Render is the gnoweb frontend. "" (or "page/<n>") lists adapters
// for sale, 20 per page; "adapter/<id>" shows one adapter.
func Render(path string) string {
	if strings.HasPrefix(path, "adapter/") {
		id, err := strconv.Atoi(path[len("adapter/"):])
		if err != nil || id < 1 || id > len(adapters) {
			return renderHeader() + "Adapter not found. Open the catalogue root to browse listings.\n"
		}
		a := adapters[id-1]
		out := renderHeader()
		out += renderAdapter(a)
		out += "## After you buy\n\n"
		out += "1. Download the file from the listing URL above.\n"
		out += "2. Verify it: `sha256sum <file>` must equal the Adapter SHA-256 above. " +
			"If it differs, the file was swapped or corrupted — do not use it.\n"
		out += "3. Check your licence any time: `HasAccess(" + strconv.Itoa(a.ID) + ", yourAddress)`.\n"
		out += "4. Rate it 1 to 5: `RateAdapter(" + strconv.Itoa(a.ID) + ", stars)`. " +
			"One rating per buyer; rating again changes it.\n\n"
		out += "Your licence is for life and includes later versions. " +
			"Every version's hash stays on record: `GetVersionHash(" + strconv.Itoa(a.ID) + ", version)`.\n"
		return out
	}
	page := 1
	if strings.HasPrefix(path, "page/") {
		n, err := strconv.Atoi(path[len("page/"):])
		if err != nil || n < 1 {
			return renderHeader() + "Page not found.\n"
		}
		page = n
	} else if path != "" {
		return renderHeader() + "Page not found. Try the catalogue root, `page/<n>`, or `adapter/<id>`.\n"
	}

	active := []Adapter{}
	for _, a := range adapters {
		if a.Active {
			active = append(active, a)
		}
	}
	pages := (len(active) + pageSize - 1) / pageSize
	if pages == 0 {
		pages = 1
	}
	if page > pages {
		return renderHeader() + "Page not found. The catalogue has " + strconv.Itoa(pages) + " page(s).\n"
	}

	out := renderHeader()
	listings, sales, volume := Stats()
	out += "| Listings | Licences sold | Volume |\n|---|---|---|\n"
	out += "| " + strconv.Itoa(listings) + " | " + strconv.Itoa(sales) +
		" | " + formatGNOT(volume) + " GNOT |\n\n"
	out += "## How it works\n\n"
	out += "1. **Creator** publishes the SHA-256 hash, download URL, and price of an adapter file.\n"
	out += "2. **Buyer** pays exactly the price. The realm splits it **90% creator / 10% bazaar fee** in the same transaction.\n"
	out += "3. The purchase is a **lifetime licence**, including later versions, recorded on-chain.\n"
	out += "4. Buyer downloads the file and verifies it against the hash recorded here.\n\n"
	out += "## Adapters for sale (page " + strconv.Itoa(page) + " of " + strconv.Itoa(pages) + ")\n\n"
	if len(active) == 0 {
		if len(adapters) == 0 {
			out += "No adapters yet. Be the first to publish.\n\n"
		} else {
			out += "No adapters currently for sale.\n\n"
		}
	} else {
		start := (page - 1) * pageSize
		end := start + pageSize
		if end > len(active) {
			end = len(active)
		}
		for _, a := range active[start:end] {
			out += renderAdapter(a)
		}
		if page < pages {
			out += "More adapters: open `page/" + strconv.Itoa(page+1) + "`.\n\n"
		}
	}
	out += "## How to buy\n\n"
	out += "Pick an adapter above and call `BuyAdapter(ID)` with exactly its price attached in ugnot " +
		"(`-send <price>ugnot`; free adapters take no coins). Overpaying, underpaying, the wrong denom, " +
		"buying twice, and buying your own adapter are all rejected, so no coins can be stranded here.\n\n"
	out += "Then download from the listing URL and check `sha256sum <file>` against the hash in the listing. " +
		"`HasAccess(ID, yourAddress)` confirms your licence, `LicensesOf(yourAddress)` lists everything you own, " +
		"and `RateAdapter(ID, stars)` rates it 1 to 5.\n\n"
	out += "## How to sell\n\n"
	out += "1. Hash your file: `sha256sum file.safetensors`.\n"
	out += "2. `PublishAdapter(name, baseModel, adapterHash, previewHash, description, price)` — " +
		"price in ugnot (1000000 ugnot = 1 GNOT), 0 for free, otherwise a multiple of 10 so the 90/10 split is exact.\n"
	out += "3. `SetDownloadURL(ID, url)` and `SetPreviewURL(ID, url)` (https only). " +
		"The on-chain hash pins the exact file, so you can move hosts later by updating the URL.\n"
	out += "4. Ship updates with `PublishVersion(ID, newHash, newPrice)`; existing buyers keep access, " +
		"and every version's hash stays verifiable.\n"
	return out
}
