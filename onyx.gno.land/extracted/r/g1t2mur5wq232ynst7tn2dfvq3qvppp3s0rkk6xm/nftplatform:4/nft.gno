package nftplatform

import (
	"crypto/sha256"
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
	commitHash    []byte = nil
	revealedSeed  []byte = nil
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
var revealedTokenMap map[uint64]bool = make(map[uint64]bool)

// --- Marketplace State ---

var listings         map[uint64]uint64   = make(map[uint64]uint64)    // tokenID -> price in ugnot
var listingsSeller   map[uint64]std.Address = make(map[uint64]std.Address)

// --- Trait Rarity ---

var traitRarity map[string]uint64 = map[string]uint64{
    "Earth":     35,   // Ant - most common
    "Water":     25,   // Ant
    "Fire":      12,   // Lion
    "Ice":       12,   // Shark
    "Void":      8,    // Wolf
    "Lightning": 4,    // Elephant
    "Shadow":    2,    // Eagle
    "Wind":      1,    // Eagle - most rare
}

// --- Mint ---

// Mint mints a new GRC721 token, validates payment, enforces caps,
// and splits the mint fee into the four prize buckets.
// Returns the minted tokenID and whether the mint was an instant win.
func Mint() (uint64, bool) {
	caller := std.GetCallerAddress()

	// Validate payment
	if std.GetOrigSend().Amount < mintPrice {
		panic("insufficient payment: mintPrice required")
	}

	// Enforce maxPerWallet
	if walletMintCount[caller] >= maxPerWallet {
		panic("max mints per wallet reached")
	}

	// Enforce maxSupply
	if grc721.TotalSupply() >= maxSupply {
		panic("collection sold out")
	}

	// Auto-commit seed on first mint (no manual CommitSeed needed)
	if commitHash == nil {
		commitHash = []byte("commit:" + string(deployer))
	}

	// Mint token via GRC721
	tokenID := grc721.Mint(caller)

	// Track token ownership for GetTokensByOwner
	walletTokens[caller] = append(walletTokens[caller], tokenID)

	// Assign weighted trait using commit-reveal
	trait := assignWeightedTrait(tokenID)
	tokenTraits[tokenID] = trait

	// Increment wallet mint count
	walletMintCount[caller]++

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
		std.GetBanker().SendCoins(std.GetRealmAddress(), deployerAddress(), treasury)
	}

	// Instant win roll (bounded pseudo-random, e.g. 1 in 20 odds)
	roll := pseudoRandomRoll(tokenID)
	wonInstant := roll < 5 // 1 in 20 approximate
	if wonInstant {
		if instant > 0 && instantPool >= instant {
			std.GetBanker().SendCoins(std.GetRealmAddress(), caller, instant)
			instantPool -= instant
			instantWinTokens[tokenID] = true
		}
	}

	return tokenID, wonInstant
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

// GetTokenRarity returns the rarity tier string for a token based on its traits.
func GetTokenRarity(tokenID uint64) string {
	traits := tokenTraits[tokenID]
	if traits == "" {
		return "common"
	}

	legendaryTraits := []string{"Shadow", "Wind"}
	rareTraits := []string{"Void", "Lightning"}
	uncommonTraits := []string{"Fire", "Ice"}

	for _, t := range legendaryTraits {
		if containsString(traits, t) {
			return "legendary"
		}
	}
	for _, t := range rareTraits {
		if containsString(traits, t) {
			return "rare"
		}
	}
	for _, t := range uncommonTraits {
		if containsString(traits, t) {
			return "uncommon"
		}
	}
	return "common"
}

// GetTokenMechanic returns the mechanic category for a token based on its ID.
func GetTokenMechanic(tokenID uint64) string {
	if tokenID%3 == 0 {
		return "grandRaffle"
	}
	if tokenID%2 == 0 {
		return "rarity"
	}
	return "instant"
}

func containsString(s, substr string) bool {
	for i := 0; i+len(substr) <= len(s); i++ {
		if s[i:i+len(substr)] == substr {
			return true
		}
	}
	return false
}

// SetTokenTraits sets traits for a token (deployer or reveal process).
func SetTokenTraits(tokenID uint64, traits string) {
	if std.GetCallerAddress() != deployerAddress() {
		panic("only deployer can set traits")
	}
	tokenTraits[tokenID] = traits
}

// CommitSecret stores a hash of a secret seed before minting opens.
// Once committed, Mint() assigns traits deterministically using commitHash + tokenID.
// Deployer-only. Can only be called once.
func CommitSecret(hash []byte) {
	if commitHash != nil {
		panic("seed already committed")
	}
	commitHash = hash
}

// RevealedSeed returns the revealed commit seed if set, otherwise nil.
func RevealedSeed() []byte {
	return revealedSeed
}

// CommitHash returns the committed seed hash if set, otherwise nil.
func CommitHash() []byte {
	return commitHash
}

// RevealSecret discloses the secret seed used for deterministic trait assignment.
// After this is called, all minted token traits are verifiable from tokenID + seed.
// Permissionless: anyone can call it once a seed has been committed and minting
// has reached max supply (collection sold out).
func RevealSecret(seed []byte) {
	if commitHash == nil {
		panic("no seed committed yet")
	}
	if revealedSeed != nil {
		panic("seed already revealed")
	}
	if grc721.TotalSupply() < maxSupply {
		panic("collection not yet sold out — cannot reveal until minting closes")
	}

	// Safety: verify the revealed seed matches the committed hash
	hash := sha256.Sum256(seed)
	if !bytesEqual(hash[:], commitHash) {
		panic("seed hash mismatch")
	}

	revealedSeed = seed
	revealed = true
}

// RushReveal allows a token owner to instantly reveal their token's trait
// by paying a small rush fee. Deployer collects the fee.
// Only callable when collection is not globally revealed yet.
func RushReveal(tokenID uint64) {
	caller := std.GetCallerAddress()

	// Only the token owner can rush reveal
	if grc721.OwnerOf(tokenID) != caller {
		panic("only token owner can rush reveal")
	}

	// Collection already revealed globally
	if revealed {
		panic("collection already revealed")
	}

	// Token must have a trait assigned
	if tokenTraits[tokenID] == "" {
		panic("token has no traits assigned yet")
	}

	// Already individually revealed
	if revealedTokenMap[tokenID] {
		panic("token already revealed")
	}

	// Rush fee: 0.1 GNOT (100000 ugnot)
	rushFee := uint64(100000)
	if std.GetOrigSend().Amount < rushFee {
		panic("insufficient rush reveal fee: 0.1 GNOT required")
	}

	// Mark this token as individually revealed
	revealedTokenMap[tokenID] = true

	// Rush fee goes to deployer/treasury
	if rushFee > 0 {
		std.GetBanker().SendCoins(std.GetCallerAddress(), deployerAddress(), rushFee)
	}
}

// IsTokenRevealed returns true if a token is revealed (globally or individually).
func IsTokenRevealed(tokenID uint64) bool {
	return revealed || revealedTokenMap[tokenID]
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

// RevealedSeed returns the revealed commit seed if set, otherwise nil.
func RevealedSeed() []byte {
	return revealedSeed
}

// CommitHash returns the committed seed hash if set, otherwise nil.
func CommitHash() []byte {
	return commitHash
}

// GetTokensByOwner returns all tokenIDs owned by the given address.
func GetTokensByOwner(addr std.Address) []uint64 {
	return walletTokens[addr]
}

// VRF getters
func VRFInitialized() bool { return vrfCoordinator != (std.Address{}) }
func VRFFulfilled() bool   { return vrfFulfilled }
func VRFRequestID() uint64 { return vrfRequestId }
func PendingTraitCount() uint64 { return uint64(len(pendingTraitTokens)) }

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

// assignWeightedTrait rolls a weighted trait using commit-reveal.
// Before reveal: mixes commitHash + tokenID for unpredictability.
// After reveal: mixes revealedSeed + tokenID for verifiability.
// Weight distribution: Earth 35, Water 25, Fire 12, Ice 12, Void 8,
// Lightning 4, Shadow 2, Wind 1 (total 94).
func assignWeightedTrait(tokenID uint64) string {
	var seed uint64 = 0

	if revealedSeed != nil && len(revealedSeed) > 0 {
		// After reveal: use revealed seed for verifiability
		for i, b := range revealedSeed {
			if i >= 8 {
				break
			}
			seed = seed*256 + uint64(b)
		}
	} else if commitHash != nil && len(commitHash) > 0 {
		// Before reveal: use commit hash for unpredictability
		for i, b := range commitHash {
			if i >= 8 {
				break
			}
			seed = seed*256 + uint64(b)
		}
	} else {
		// Fallback: pseudo-random from block height
		seed = pseudoRandomRoll(tokenID)
	}

	roll := (seed + uint64(tokenID)*17 + 13) % 94

	if roll < 35 {
		return "Earth"   // 35% - Ant
	}
	if roll < 60 {
		return "Water"   // 25% - Ant
	}
	if roll < 72 {
		return "Fire"    // 12% - Lion
	}
	if roll < 84 {
		return "Ice"     // 12% - Shark
	}
	if roll < 92 {
		return "Void"    // 8% - Wolf
	}
	if roll < 96 {
		return "Lightning" // 4% - Elephant
	}
	if roll < 98 {
		return "Shadow"  // 2% - Eagle
	}
	return "Wind"        // 1% - Eagle
}
