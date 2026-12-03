package nftmarketplace_v3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// errPrefix is prepended to every panic so errors are traceable to this realm.
const errPrefix = "nftmarketplace:"

const (
	gnotDenom          = "ugnot"
	mintPrice          = int64(10000000)
	maxNameLength      = 80
	maxDescriptionLength = 500
	maxURILength       = 2048
	maxRoyaltyBPS      = 1000 // 10%
)

var (
	nfts               []*NFT
	nextNFTID          = 1
	admin              address
	paused             bool
	collections        []*Collection
	nextCollectionID   = 1
	operatorApprovals  []*OperatorApproval
)

type OperatorApproval struct {
	Owner    address
	Operator address
	Approved bool
}

func init(cur realm) {
	admin = cur.Previous().Address()
	collections = append(collections, &Collection{
		ID:      "default",
		Name:    "Default Collection",
		Symbol:  "DEF",
		Creator: admin,
		Supply:  0,
	})
}

// --- Guard and validation helpers ---

// requireNotPaused panics when the marketplace is circuit-broken.
func requireNotPaused() {
	if paused {
		panic(errPrefix + " paused: marketplace is temporarily halted")
	}
}

// requireAdmin panics when the caller is not the realm admin.
func requireAdmin(cur realm) {
	if cur.Previous().Address() != admin {
		panic(errPrefix + " unauthorized: only the admin can perform this action")
	}
}

// requireValidAddress panics when addr is not a valid Gno address.
func requireValidAddress(addr address, field string) {
	if !addr.IsValid() {
		panic(errPrefix + " invalid address: " + field + " is not a valid Gno address")
	}
}

// requirePositiveAmount panics when amount <= 0.
func requirePositiveAmount(amount int64, field string) {
	if amount <= 0 {
		panic(errPrefix + " invalid amount: " + field + " must be greater than zero")
	}
}

// requireRoyaltyBPSRange panics when bps is outside [0, maxRoyaltyBPS].
func requireRoyaltyBPSRange(bps int64) {
	if bps < 0 || bps > maxRoyaltyBPS {
		panic(errPrefix + " invalid royalty: royaltyBPS must be between 0 and " +
			strconv.FormatInt(maxRoyaltyBPS, 10))
	}
}

// validRoyaltyBPS returns true when bps is within the allowed range.
func validRoyaltyBPS(bps int64) bool {
	return bps >= 0 && bps <= maxRoyaltyBPS
}

// --- Public mutating functions ---

func MintNFT(cur realm, name, description, imageURI, metadataURI string) {
	runtime.AssertOriginCall()
	requireNotPaused()

	if !validNFTInput(name, description, imageURI, metadataURI) {
		panic(errPrefix + " invalid metadata: name, description, imageURI, or metadataURI failed validation")
	}

	owner := requireExactPayment(cur, mintPrice)

	nft := &NFT{
		ID:           nextNFTID,
		CollectionID: "default",
		Name:         name,
		Description:  description,
		ImageURI:     imageURI,
		MetadataURI:  metadataURI,
		Creator:      owner,
		Owner:        owner,
		RoyaltyBPS:   0,
	}
	nfts = append(nfts, nft)
	nextNFTID++

	for _, c := range collections {
		if c.ID == "default" {
			c.Supply++
		}
	}

	sendRealmCoins(cur, admin, mintPrice)

	chain.Emit("Minted", "collection", "default", "token", strconv.Itoa(nft.ID),
		"creator", nft.Creator.String(), "owner", nft.Owner.String(),
		"price", strconv.FormatInt(mintPrice, 10), "currency", gnotDenom)
}

func ListNFT(cur realm, id int, price int64) {
	runtime.AssertOriginCall()
	requireNotPaused()

	if price <= 0 {
		panic(errPrefix + " invalid amount: listing price must be greater than zero")
	}

	caller := requireDirectUser(cur)

	nft := findNFT(id)
	if nft == nil {
		panic(errPrefix + " not found: NFT #" + strconv.Itoa(id) + " does not exist")
	}
	if nft.Owner != caller {
		panic(errPrefix + " unauthorized: only the owner can list this NFT")
	}

	nft.Listed = true
	nft.ListingPrice = price

	chain.Emit("Listed", "collection", nft.CollectionID, "token", strconv.Itoa(id),
		"owner", nft.Owner.String(), "price", strconv.FormatInt(price, 10), "currency", gnotDenom)
}

func TransferNFT(cur realm, id int, recipient address) {
	runtime.AssertOriginCall()
	requireNotPaused()

	owner := requireNoPayment(cur)

	nft := findNFT(id)
	if nft == nil {
		panic(errPrefix + " not found: NFT #" + strconv.Itoa(id) + " does not exist")
	}
	if nft.Owner != owner {
		panic(errPrefix + " unauthorized: only the owner can transfer this NFT")
	}
	requireValidAddress(recipient, "recipient")
	if recipient == owner {
		panic(errPrefix + " invalid address: recipient cannot be the current owner")
	}

	nft.Owner = recipient

	chain.Emit("Transferred", "collection", nft.CollectionID, "token", strconv.Itoa(id),
		"from", owner.String(), "to", recipient.String())
}
// --- Admin functions ---

func SetPaused(cur realm, pausedVal bool) {
	requireAdmin(cur)
	paused = pausedVal
}

func SetRoyaltyBPS(cur realm, id int, bps int64) {
	runtime.AssertOriginCall()
	requireNotPaused()

	nft := findNFT(id)
	if nft == nil {
		panic(errPrefix + " not found: NFT #" + strconv.Itoa(id) + " does not exist")
	}
	caller := cur.Previous().Address()
	if caller != nft.Owner && caller != admin {
		panic(errPrefix + " unauthorized: only the NFT owner or admin can set royalty")
	}
	requireRoyaltyBPSRange(bps)

	nft.RoyaltyBPS = bps

	chain.Emit("RoyaltyUpdated", "collection", "default", "token", strconv.Itoa(id),
		"royaltyBPS", strconv.FormatInt(bps, 10))
}

// --- Collection and approval functions ---

func CreateCollection(cur realm, name, symbol string) string {
	runtime.AssertOriginCall()
	requireNotPaused()

	caller := cur.Previous().Address()
	if !validCollectionName(name) || !validSymbol(symbol) {
		panic(errPrefix + " invalid collection: name must be 1-80 chars, symbol 1-10 chars")
	}

	id := strconv.Itoa(nextCollectionID)
	nextCollectionID++

	collections = append(collections, &Collection{
		ID:      id,
		Name:    name,
		Symbol:  symbol,
		Creator: caller,
		Supply:  0,
	})

	chain.Emit("CollectionCreated", "collection", id, "creator", caller.String(), "name", name, "symbol", symbol)
	return id
}

func Approve(cur realm, to address, id int) {
	runtime.AssertOriginCall()
	requireNotPaused()

	caller := cur.Previous().Address()
	nft := findNFT(id)
	if nft == nil {
		panic(errPrefix + " not found: NFT #" + strconv.Itoa(id) + " does not exist")
	}
	if nft.Owner != caller {
		panic(errPrefix + " unauthorized: only the owner can approve this NFT")
	}
	requireValidAddress(to, "to")
	if to == caller {
		panic(errPrefix + " invalid address: cannot approve self")
	}

	nft.Approved = to

	chain.Emit("Approved", "collection", nft.CollectionID, "token", strconv.Itoa(id),
		"owner", nft.Owner.String(), "approved", to.String())
}

func SetApprovalForAll(cur realm, operator address, approved bool) {
	runtime.AssertOriginCall()
	requireNotPaused()

	caller := cur.Previous().Address()
	requireValidAddress(operator, "operator")
	if operator == caller {
		panic(errPrefix + " invalid address: operator cannot be self")
	}

	var found *OperatorApproval
	for _, oa := range operatorApprovals {
		if oa.Owner == caller && oa.Operator == operator {
			found = oa
			break
		}
	}
	if found == nil {
		operatorApprovals = append(operatorApprovals, &OperatorApproval{
			Owner:    caller,
			Operator: operator,
			Approved: approved,
		})
	} else {
		found.Approved = approved
	}

	chain.Emit("ApprovalForAll", "owner", caller.String(), "operator", operator.String(),
		"approved", strconv.FormatBool(approved))
}

func TransferFrom(cur realm, from, to address, id int) {
	runtime.AssertOriginCall()
	requireNotPaused()

	caller := cur.Previous().Address()
	nft := findNFT(id)
	if nft == nil {
		panic(errPrefix + " not found: NFT #" + strconv.Itoa(id) + " does not exist")
	}
	if nft.Owner != from {
		panic(errPrefix + " unauthorized: token is not owned by sender")
	}
	if caller != nft.Owner && caller != nft.Approved && !isApprovedForAll(nft.Owner, caller) {
		panic(errPrefix + " unauthorized: caller is not owner, approved, or operator")
	}
	requireValidAddress(to, "to")
	if to == nft.Owner {
		panic(errPrefix + " invalid address: recipient cannot be the current owner")
	}

	nft.Owner = to
	nft.Approved = address("")

	chain.Emit("Transferred", "collection", nft.CollectionID, "token", strconv.Itoa(id),
		"from", from.String(), "to", to.String())
}

func OwnerOf(id int) address {
	nft := findNFT(id)
	if nft == nil {
		panic(errPrefix + " not found: NFT #" + strconv.Itoa(id) + " does not exist")
	}
	return nft.Owner
}

func IsApprovedOrOwner(cur realm, caller address, id int) bool {
	nft := findNFT(id)
	if nft == nil {
		return false
	}
	if caller == nft.Owner {
		return true
	}
	if caller == nft.Approved {
		return true
	}
	return isApprovedForAll(nft.Owner, caller)
}

func GetCreator(id int) address {
	nft := findNFT(id)
	if nft == nil {
		return address("")
	}
	return nft.Creator
}

// --- Read functions ---

func GetMintPriceUGNOT() int64 {
	return mintPrice
}

func GetRoyaltyBPS(id int) int64 {
	nft := findNFT(id)
	if nft == nil {
		return 0
	}
	return nft.RoyaltyBPS
}

func IsPaused() bool {
	return paused
}

func GetNFTsJSON() string {
	output := "["
	for i, nft := range nfts {
		if i > 0 {
			output += ","
		}
		output += nft.JSON()
	}
	return output + "]"
}

// --- Input validation ---

func validNFTInput(name, description, imageURI, metadataURI string) bool {
	if strings.TrimSpace(name) == "" || len(name) > maxNameLength {
		return false
	}
	if len(description) > maxDescriptionLength {
		return false
	}
	if !validURI(imageURI) || !validURI(metadataURI) {
		return false
	}
	return !hasUnsupportedControlChars(name) &&
		!hasUnsupportedControlChars(description) &&
		!hasUnsupportedControlChars(imageURI) &&
		!hasUnsupportedControlChars(metadataURI)
}

func validURI(uri string) bool {
	if len(uri) == 0 || len(uri) > maxURILength {
		return false
	}
	return strings.HasPrefix(uri, "https://") || strings.HasPrefix(uri, "ipfs://")
}

func hasUnsupportedControlChars(value string) bool {
	for _, char := range value {
		if char < 32 && char != '\n' && char != '\r' && char != '\t' {
			return true
		}
	}
	return false
}

// --- Internal helpers ---

// isApprovedForAll returns true when operator is approved for all tokens of owner.
func isApprovedForAll(owner, operator address) bool {
	for _, oa := range operatorApprovals {
		if oa.Owner == owner && oa.Operator == operator && oa.Approved {
			return true
		}
	}
	return false
}

// validCollectionName validates a collection name.
func validCollectionName(name string) bool {
	return len(strings.TrimSpace(name)) > 0 && len(name) <= 80 && !hasUnsupportedControlChars(name)
}

// validSymbol validates a collection symbol.
func validSymbol(symbol string) bool {
	return len(strings.TrimSpace(symbol)) > 0 && len(symbol) <= 10 && !hasUnsupportedControlChars(symbol)
}

func findNFT(id int) *NFT {
	for _, nft := range nfts {
		if nft.ID == id {
			return nft
		}
	}
	return nil
}

func requireDirectUser(cur realm) address {
	caller := cur.Previous()
	if !unsafe.PreviousRealm().IsUserCall() {
		panic(errPrefix + " unauthorized: only a direct user transaction is allowed")
	}
	return caller.Address()
}

func requireNoPayment(cur realm) address {
	owner := requireDirectUser(cur)
	if !unsafe.OriginSend().IsZero() {
		panic(errPrefix + " invalid payment: this action does not accept a payment")
	}
	return owner
}

func requireExactPayment(cur realm, amount int64) address {
	owner := requireDirectUser(cur)
	requirePayment(amount)
	return owner
}

func requirePayment(amount int64) {
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent.AmountOf(gnotDenom) != amount {
		panic(errPrefix + " invalid payment: expected exactly " +
			strconv.FormatInt(amount, 10) + " " + gnotDenom + ", received " +
			strconv.FormatInt(sent.AmountOf(gnotDenom), 10) + " " + gnotDenom +
			" across " + strconv.Itoa(len(sent)) + " coin denomination(s)")
	}
}

func sendRealmCoins(cur realm, recipient address, amount int64) {
	if amount <= 0 {
		return
	}
	requireValidAddress(recipient, "recipient")
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(),
		recipient,
		chain.NewCoins(chain.NewCoin(gnotDenom, amount)),
	)
}

// --- JSON serialization ---

func (n NFT) JSON() string {
	return "{" +
		`"id":` + strconv.Itoa(n.ID) +
		`,"name":` + strconv.Quote(n.Name) +
		`,"description":` + strconv.Quote(n.Description) +
		`,"imageURI":` + strconv.Quote(n.ImageURI) +
		`,"metadataURI":` + strconv.Quote(n.MetadataURI) +
		`,"creator":` + strconv.Quote(n.Creator.String()) +
		`,"owner":` + strconv.Quote(n.Owner.String()) +
		`,"royaltyBPS":` + strconv.FormatInt(n.RoyaltyBPS, 10) +
		`,"listed":` + strconv.FormatBool(n.Listed) +
		`,"listingPrice":` + strconv.FormatInt(n.ListingPrice, 10) +
		"}"
}
