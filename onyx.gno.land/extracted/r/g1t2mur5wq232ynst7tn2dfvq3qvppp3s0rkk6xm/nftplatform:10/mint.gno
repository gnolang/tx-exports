package nftplatform

import (
	"chain"

	"gno.land/p/nt/ufmt/v0"
)

// Mint purchases one NFT from the collection.
//
// The caller must send exactly mintPrice ugnot. The fee is split into the
// treasury (deployer) and the three prize-pool accounting buckets. Tokens are
// assigned sequential 1-based IDs.
func Mint(cur realm) uint64 {
	caller := cur.Previous().Address()

	if mintingClosed {
		panic("minting is closed")
	}

	supply := mintedCount()
	if supply >= maxSupply {
		panic("collection is sold out")
	}

	if walletMintCount[caller] >= maxPerWallet {
		panic("wallet mint limit reached")
	}

	if ugnotSent() != mintPrice {
		panic("mint requires exact payment of 7000000ugnot")
	}

	id := supply + 1
	if err := ledger.Mint(caller, grcTokenID(id)); err != nil {
		panic(err)
	}

	registerMintedToken(caller, id)
	creditMintFee(cur)

	chain.Emit(
		"Mint",
		"caller", caller.String(),
		"tokenID", tokenIDString(id),
		"supply", tokenIDString(mintedCount()),
	)

	return id
}

// creditMintFee splits the mint payment across the treasury and the pools.
func creditMintFee(cur realm) {
	treasury := mintPrice * treasuryPct / 100
	instant := mintPrice * instantPct / 100
	rarity := mintPrice * rarityPct / 100
	grand := mintPrice * grandPct / 100

	instantPool += instant
	rarityPool += rarity
	grandRafflePool += grand

	sendUgnot(cur, deployer, treasury)
}

// CloseMinting lets the deployer stop sales before the supply cap is reached.
func CloseMinting(cur realm) {
	assertDeployer(cur)
	mintingClosed = true
}

// SeedPools lets the deployer fund the prize pools before or during the sale.
// The sent ugnot is divided across the three pools by their configured weights.
func SeedPools(cur realm) {
	assertDeployer(cur)

	amount := ugnotSent()
	if amount == 0 {
		panic("SeedPools requires a positive ugnot payment")
	}

	weightTotal := instantPct + rarityPct + grandPct
	instant := amount * instantPct / weightTotal
	rarity := amount * rarityPct / weightTotal
	grand := amount - instant - rarity

	instantPool += instant
	rarityPool += rarity
	grandRafflePool += grand

	chain.Emit(
		"SeedPools",
		"instant", tokenIDString(instant),
		"rarity", tokenIDString(rarity),
		"grandRaffle", tokenIDString(grand),
	)
}

// --- Getters ---

func MaxSupply() uint64 { return maxSupply }

func MintPrice() uint64 { return mintPrice }

func MaxPerWallet() uint64 { return maxPerWallet }

func TotalSupply() uint64 { return mintedCount() }

func MintingClosed() bool { return mintingIsClosed() }

func WalletMintCount(owner address) uint64 { return walletMintCount[owner] }

func InstantPoolBalance() uint64 { return instantPool }

func RarityPoolBalance() uint64 { return rarityPool }

func GrandRafflePoolBalance() uint64 { return grandRafflePool }

// GetMintStatsJSON returns the live mint configuration and supply as JSON.
func GetMintStatsJSON() string {
	return "{" +
		"\"maxSupply\":" + ufmt.Sprintf("%d", maxSupply) + "," +
		"\"mintPrice\":" + ufmt.Sprintf("%d", mintPrice) + "," +
		"\"maxPerWallet\":" + ufmt.Sprintf("%d", maxPerWallet) + "," +
		"\"totalSupply\":" + ufmt.Sprintf("%d", mintedCount()) + "," +
		"\"mintingClosed\":" + boolString(mintingIsClosed()) + "," +
		"\"revealed\":" + boolString(revealed) +
		"}"
}
