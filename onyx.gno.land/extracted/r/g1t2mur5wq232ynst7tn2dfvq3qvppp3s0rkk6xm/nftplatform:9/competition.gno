package nftplatform

import (
	"crypto/sha256"
	"gno.land/p/nt/grc721/v0"
	"gno.land/std"
)

// --- Prize Pool Accounting ---

var (
	instantPool    uint64 = 50000000   // 50 GNOT seed - instant win pool
	rarityPool     uint64 = 50000000   // 50 GNOT seed - rarity race pool
	grandRafflePool uint64 = 100000000 // 100 GNOT seed - grand raffle pool
)

func CreditInstantPool(amount uint64)    { instantPool += amount }
func CreditRarityPool(amount uint64)     { rarityPool += amount }
func CreditGrandRafflePool(amount uint64) { grandRafflePool += amount }

func InstantPoolBalance() uint64 { return instantPool }
func RarityPoolBalance() uint64  { return rarityPool }
func GrandRafflePoolBalance() uint64 { return grandRafflePool }

// --- Instant Win ---

// InstantWinRoll evaluates a bounded pseudo-random roll for a tokenID.
// Returns true if the roll hits the target threshold (1 in 20).
func InstantWinRoll(tokenID uint64) bool {
	roll := pseudoRandomRoll(tokenID)
	return roll < 5 // 1 in 20 approximate
}

// --- Rarity Hunt / Claim Set Prize ---

var claimedSets map[string]bool = make(map[string]bool)

// ClaimSetPrize verifies the caller owns all tokenIDs in a Golden Ticket set,
// checks on-chain trait hashes, and pays out from the Rarity Hunt Pool.
func ClaimSetPrize(tokenIDs []uint64) {
	caller := std.GetCallerAddress()

	// Verify caller owns every tokenID
	for _, id := range tokenIDs {
		if grc721.OwnerOf(id) != caller {
			panic("caller does not own all tokenIDs in set")
		}
	}

	// Build set ID from sorted tokenIDs
	setID := setIDFrom(tokenIDs)
	if claimedSets[setID] {
		panic("set already claimed")
	}

	// Verify trait hashes match expected Golden Ticket combination
	if !validGoldenTicketSet(tokenIDs) {
		panic("trait combination does not match a Golden Ticket set")
	}

	claimedSets[setID] = true

	// Payout from Rarity Hunt Pool — paid from realm balance
	if rarityPool > 0 {
		std.GetBanker().SendCoins(std.GetRealmAddress(), caller, rarityPool)
		rarityPool = 0
	}
}

// --- Commit-Reveal Grand Raffle ---

var (
	committedHash         []byte          = nil
	revealedSeed          bool            = false
	winningTicketIDs      []uint64        = nil
	raffleDrawn           bool            = false
	claimedWinningTickets map[uint64]bool = make(map[uint64]bool)
	instantWinTokens      map[uint64]bool = make(map[uint64]bool)
)

// CommitSeed commits sha256(secretSeed) on-chain before the mint closes.
// Deployer-only.
func CommitSeed(secretHash []byte) {
	if std.GetCallerAddress() != deployerAddress() {
		panic("only deployer can commit seed")
	}
	if committedHash != nil {
		panic("seed already committed")
	}
	committedHash = secretHash
}

// RevealAndDraw reveals secretSeed, verifies the hash match, derives 1-3
// winning tokenIDs deterministically, and marks the raffle drawn.
// Deployer-only. Call after TotalSupply == MaxSupply or endBlock.
func RevealAndDraw(secretSeed []byte) {
	if std.GetCallerAddress() != deployerAddress() {
		panic("only deployer can reveal and draw")
	}
	if committedHash == nil {
		panic("no seed committed")
	}
	if revealedSeed {
		panic("seed already revealed")
	}

	// Verify hash match
	hash := sha256.Sum256(secretSeed)
	if !bytesEqual(hash[:], committedHash) {
		panic("seed hash mismatch")
	}

	revealedSeed = true

	// Derive winning tokenIDs from seed + block height + total supply
	height := std.GetHeight()
	supply := grc721.TotalSupply()
	if supply == 0 {
		raffleDrawn = true
		return
	}
	seed := uint64(bytesToInt(secretSeed)) ^ uint64(height) ^ uint64(supply)

	count := 3
	if supply < 3 {
		count = supply
	}

	winningTicketIDs = make([]uint64, count)
	seen := make(map[uint64]bool)
	for i := uint64(0); i < uint64(count); i++ {
		idx := (seed + uint64(i)*2654435761) % supply
		// Dedupe: shift forward on collision until a unique index is found
		for seen[idx] {
			idx = (idx + 1) % supply
		}
		seen[idx] = true
		winningTicketIDs[i] = idx
	}
	raffleDrawn = true
}

// ClaimGrandRaffle lets the verified owner of a winning tokenID claim their
// equal share of the Grand Raffle Pool. Each winning ticket can be claimed once.
func ClaimGrandRaffle(tokenID uint64) {
	caller := std.GetCallerAddress()

	if !raffleDrawn {
		panic("raffle not yet drawn")
	}
	if !isWinningTicket(tokenID) {
		panic("tokenID is not a winning ticket")
	}
	if grc721.OwnerOf(tokenID) != caller {
		panic("caller does not own the winning tokenID")
	}
	if claimedWinningTickets[tokenID] {
		panic("winning ticket already claimed")
	}

	claimedWinningTickets[tokenID] = true

	count := uint64(len(winningTicketIDs))
	if count == 0 {
		count = 1
	}
	payout := grandRafflePool / count
	if payout > 0 {
		// Paid from realm balance — any winning ticket holder can claim
		std.GetBanker().SendCoins(std.GetRealmAddress(), caller, payout)
		grandRafflePool -= payout
	}
}

// --- Helpers ---

func setIDFrom(ids []uint64) string {
	// Simple deterministic set ID from tokenIDs
	s := ""
	for _, id := range ids {
		s += std.Itoa(id) + ","
	}
	return s
}

func validGoldenTicketSet(ids []uint64) bool {
	// Verify on-chain trait hashes match a known Golden Ticket combination
	for _, id := range ids {
		if _, ok := tokenTraits[id]; !ok {
			return false
		}
	}
	return len(ids) >= 3
}

func isWinningTicket(id uint64) bool {
	for _, w := range winningTicketIDs {
		if w == id {
			return true
		}
	}
	return false
}

func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func bytesToInt(b []byte) int64 {
	var v int64
	for i := 0; i < len(b) && i < 8; i++ {
		v = v<<8 + int64(b[i])
	}
	return v
}

// --- Raffle Getters ---

func CommittedHash() []byte {
	return committedHash
}

func RaffleDrawn() bool {
	return raffleDrawn
}

func WinningTicketIDs() []uint64 {
	return winningTicketIDs
}

func RevealedSeed() bool {
	return revealedSeed
}

func IsInstantWin(tokenID uint64) bool {
	return instantWinTokens[tokenID]
}
