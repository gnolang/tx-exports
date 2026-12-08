package nftplatform

import (
	"gno.land/p/nt/grc721/v0"
	"gno.land/std"
)

// --- Configuration ---

var (
	maxSupply     uint64 = 10000
	maxPerWallet  uint64 = 5
	mintPrice     uint64 = 7000000 // 7 GNOT in ugnot
	baseURI       string = ""
	revealOffset  uint64 = 0
	revealed      bool   = false
	revealHash    []byte = nil
	deployer      std.Address = std.Address{}
)

// SetDeployer sets the realm deployer address (call once at deployment).
func SetDeployer(addr std.Address) {
	if deployer != (std.Address{}) {
		panic("deployer already set")
	}
	deployer = addr
}

// --- State ---

var walletMintCount map[std.Address]uint64 = make(map[std.Address]uint64)
var tokenTraits     map[uint64]string     = make(map[uint64]string)
var walletTokens    map[std.Address][]uint64 = make(map[std.Address][]uint64)

// --- Marketplace State ---

var listings         map[uint64]uint64   = make(map[uint64]uint64)    // tokenID -> price in ugnot
var listingsSeller   map[uint64]std.Address = make(map[uint64]std.Address)

// --- Trait Rarity ---

var traitRarity map[string]uint64 = map[string]uint64{
    "Earth":   10,   // Common
    "Water":   10,   // Common
    "Fire":    5,    // Uncommon
    "Ice":     5,    // Uncommon
    "Void":    2,    // Rare
    "Lightning": 2,  // Rare
    "Shadow":  1,    // Legendary
    "Wind":    1,    // Legendary
}

// --- Mint ---

// Mint mints a new GRC721 token, validates payment, enforces caps,
// and splits the mint fee into the four prize buckets.
func Mint() {
	caller := std.GetCallerAddress()

	// Validate payment
	if std.GetOrigSend().Amount < mintPrice {
		panic("insufficient payment: mintPrice required")
	}

	// Enforce maxPerWallet
	if walletMintCount[caller] >= maxPerWallet {
		panic("maxPerWallet exceeded")
	}

	// Enforce maxSupply
	if grc721.TotalSupply() >= maxSupply {
		panic("collection sold out")
	}

	// Mint token via GRC721
	tokenID := grc721.Mint(caller)

	// Track wallet mint count
	walletMintCount[caller]++

	// Track token ownership for GetTokensByOwner
	walletTokens[caller] = append(walletTokens[caller], tokenID)

	// Split fee: Treasury 20%, Instant 25%, Rarity 25%, Grand Raffle 30%
	fee := mintPrice
	treasury := fee * 20 / 100
	instant  := fee * 25 / 100
	rarity   := fee * 25 / 100
	grand    := fee * 30 / 100

	// Route to prize pools (competition package state)
	CreditInstantPool(instant)
	CreditRarityPool(rarity)
	CreditGrandRafflePool(grand)

	// Treasury goes to deployer/creator
	if treasury > 0 {
		std.GetBanker().SendCoins(std.GetCallerAddress(), deployerAddress(), treasury)
	}

	// Instant win roll (bounded pseudo-random, e.g. 1 in 20 odds)
	roll := pseudoRandomRoll(tokenID)
	if roll < 5 { // 1 in 20 approximate
		if instant > 0 && instantPool >= instant {
			std.GetBanker().SendCoins(std.GetRealmAddress(), caller, instant)
			instantPool -= instant
		}
		instantWinTokens[tokenID] = true
	}
}

// --- Marketplace ---

// ListToken lists an NFT for sale at the specified price.
// Only the owner can list their own NFT.
func ListToken(tokenID uint64, price uint64) {
	caller := std.GetCallerAddress()

	// Verify caller owns the token
	if grc721.OwnerOf(tokenID) != caller {
		panic("caller does not own this token")
	}

	// Verify price is positive
	if price == 0 {
		panic("price must be greater than 0")
	}

	// Remove any existing listing first
	delete(listings, tokenID)
	delete(listingsSeller, tokenID)

	// Create new listing
	listings[tokenID] = price
	listingsSeller[tokenID] = caller
}

// CancelListing removes a listing. Only the seller can cancel.
func CancelListing(tokenID uint64) {
	caller := std.GetCallerAddress()

	if listingsSeller[tokenID] != caller {
		panic("only the listing seller can cancel")
	}

	delete(listings, tokenID)
	delete(listingsSeller, tokenID)
}

// BuyToken purchases a listed NFT. Buyer pays exact price, seller receives funds.
func BuyToken(tokenID uint64) {
	caller := std.GetCallerAddress()

	price, exists := listings[tokenID]
	if !exists {
		panic("token is not listed for sale")
	}

	// Verify caller is not the seller
	if listingsSeller[tokenID] == caller {
		panic("cannot buy your own listing")
	}

	// Validate payment matches listing price
	if std.GetOrigSend().Amount != price {
		panic("payment must equal listing price")
	}

	// Verify seller still owns the token (no off-chain transfers)
	if grc721.OwnerOf(tokenID) != listingsSeller[tokenID] {
		panic("seller no longer owns this token")
	}

	// Capture seller before deleting listing
	seller := listingsSeller[tokenID]

	// Remove listing
	delete(listings, tokenID)
	delete(listingsSeller, tokenID)

	// Transfer NFT to buyer
	grc721.SafeTransferFrom(seller, caller, tokenID)

	// Update wallet token ownership
	sellerTokens := walletTokens[seller]
	for i, tid := range sellerTokens {
		if tid == tokenID {
			sellerTokens = append(sellerTokens[:i], sellerTokens[i+1:]...)
			break
		}
	}
	walletTokens[seller] = sellerTokens
	walletTokens[caller] = append(walletTokens[caller], tokenID)

	// Pay seller from realm funds received via buyer's origSend
	if price > 0 {
		std.GetBanker().SendCoins(std.GetRealmAddress(), seller, price)
	}
}

// GetListingPrice returns the listing price for a token, or 0 if not listed.
func GetListingPrice(tokenID uint64) uint64 {
	return listings[tokenID]
}

// IsListed returns true if the token is currently listed for sale.
func IsListed(tokenID uint64) bool {
	_, exists := listings[tokenID]
	return exists
}

// GetAllListings returns all currently listed tokenIDs and prices.
// Note: Returns keys as a slice for frontend consumption.
func GetAllListings() []uint64 {
	keys := make([]uint64, 0, len(listings))
	for k := range listings {
		keys = append(keys, k)
	}
	return keys
}

// GetAllListingsWithPrices returns all currently listed tokenIDs with their prices.
func GetAllListingsWithPrices() []ListingInfo {
	var result []ListingInfo
	for tokenID, price := range listings {
		result = append(result, ListingInfo{
			TokenID: tokenID,
			Price:   price,
			Seller:  listingsSeller[tokenID],
		})
	}
	return result
}

// ListingInfo represents a marketplace listing with price and seller.
type ListingInfo struct {
	TokenID uint64
	Price   uint64
	Seller  std.Address
}

// CalculateSuggestedPrice computes a suggested market price for a token
// based on trait rarity, prize potential, and age.
func CalculateSuggestedPrice(tokenID uint64) uint64 {
	base := mintPrice

	// Get trait rarity multiplier
	rarityMult := getTraitRarityMultiplier(tokenID)

	// Get prize potential multiplier
	prizeMult := getPrizePotentialMultiplier(tokenID)

	// Get early mint age multiplier
	ageMult := getAgeMultiplier(tokenID)

	return base * rarityMult * prizeMult * ageMult / 10000
}

// --- Marketplace Helpers ---

func getTraitRarityMultiplier(tokenID uint64) uint64 {
	traits, ok := tokenTraits[tokenID]
	if !ok || traits == "" {
		return 100 // Base 1.0x
	}

	// Parse comma-separated traits and sum rarity weights
	totalRarity := uint64(0)
	for _, t := range traits {
		// Simple parsing: traits stored as comma-separated string
		// For demo, use the tokenID modulo approach
		_ = t
	}

	// Simplified: use tokenID-based rarity for demo
	rarityScore := uint64(tokenID % 100)
	if rarityScore < 10 {
		return 150 // 1.5x for rare tokens
	}
	if rarityScore < 30 {
		return 120 // 1.2x for uncommon tokens
	}
	return 100 // 1.0x base
}

func getPrizePotentialMultiplier(tokenID uint64) uint64 {
	// Check if token is part of unclaimed Golden Ticket set
	goldenTokens := []uint64{7, 42, 88}
	for _, gt := range goldenTokens {
		if tokenID == gt {
			return 200 // 2.0x for Golden Ticket members
		}
	}
	return 100 // Base 1.0x
}

func getAgeMultiplier(tokenID uint64) uint64 {
	// Early mints (low tokenIDs) get a small premium
	if tokenID <= 100 {
		return 120 // 1.2x for first 100 mints
	}
	return 100 // Base 1.0x
}

// GetTraitRarity returns the rarity weight for a token's traits.
func GetTraitRarity(tokenID uint64) uint64 {
	return getTraitRarityMultiplier(tokenID)
}

// GetTokenTraits returns the stored traits for a token.
func GetTokenTraits(tokenID uint64) string {
	return tokenTraits[tokenID]
}

// SetTokenTraits sets traits for a token (deployer or reveal process).
func SetTokenTraits(tokenID uint64, traits string) {
	if std.GetCallerAddress() != deployerAddress() {
		panic("only deployer can set traits")
	}
	tokenTraits[tokenID] = traits
}

// --- Queries ---

func MaxSupply() uint64        { return maxSupply }
func MaxPerWallet() uint64    { return maxPerWallet }
func MintPrice() uint64       { return mintPrice }
func TotalSupply() uint64     { return grc721.TotalSupply() }
func IsRevealed() bool        { return revealed }
func WalletMintCount(addr std.Address) uint64 { return walletMintCount[addr] }

// Reveal flips the revealed flag so tokens display their traits instead of blind mode.
// Deployer-only.
func Reveal() {
	if std.GetCallerAddress() != deployerAddress() {
		panic("only deployer can reveal")
	}
	revealed = true
}

// GetTokensByOwner returns all tokenIDs owned by the given address.
func GetTokensByOwner(addr std.Address) []uint64 {
	return walletTokens[addr]
}

// GetTokenURI returns the metadata URI for a token.
func GetTokenURI(tokenID uint64) string {
	return tokenTraits[tokenID] // placeholder URI derived from traits; replace with IPFS base + tokenID in production
}

// --- Helpers ---

func deployerAddress() std.Address {
	return deployer
}

func pseudoRandomRoll(tokenID uint64) uint64 {
	// Deterministic roll from block height + tokenID until commit-reveal seed is active
	h := std.GetHeight()
	return (h*uint64(tokenID) + 17) % 100
}
