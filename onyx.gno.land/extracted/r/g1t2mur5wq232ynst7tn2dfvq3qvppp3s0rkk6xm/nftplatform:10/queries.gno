package nftplatform

import (
	"strconv"

	"gno.land/p/nt/ufmt/v0"
)

// GetTokensByOwner returns a comma-separated list of the owner's token IDs.
func GetTokensByOwner(owner address) string {
	ids := sortedUint64(walletTokens[owner])
	out := ""
	for i, id := range ids {
		if i > 0 {
			out += ","
		}
		out += strconv.FormatUint(id, 10)
	}
	return out
}

// GetTokensByOwnerJSON returns a JSON array string of the owner's token IDs.
func GetTokensByOwnerJSON(owner address) string {
	return uint64SliceJSON(sortedUint64(walletTokens[owner]))
}

// GetTokenOwner returns the current owner of a token as a string.
func GetTokenOwner(tokenID uint64) string {
	owner, ok := ownerOfID(tokenID)
	if !ok {
		return ""
	}
	return owner.String()
}

// GetPlayerStateJSON aggregates everything the profile page needs.
func GetPlayerStateJSON(owner address) string {
	owned := uint64SliceJSON(sortedUint64(walletTokens[owner]))
	winIDs := []uint64{}
	if revealed {
		for _, id := range walletTokens[owner] {
			if isInstantWinToken(id) {
				winIDs = append(winIDs, id)
			}
		}
	}

	return "{" +
		"\"address\":\"" + owner.String() + "\"," +
		"\"mintCount\":" + ufmt.Sprintf("%d", walletMintCount[owner]) + "," +
		"\"ownedTokens\":" + owned + "," +
		"\"instantWins\":" + uint64SliceJSON(sortedUint64(winIDs)) + "," +
		"\"ownsGoldenSet\":" + boolString(ownsGoldenSet(owner)) + "," +
		"\"goldenSetClaimed\":" + boolString(goldenSetClaimed) +
		"}"
}

// GetCollectionStatsJSON returns supply and pool totals in one call.
func GetCollectionStatsJSON() string {
	return "{" +
		"\"maxSupply\":" + ufmt.Sprintf("%d", maxSupply) + "," +
		"\"mintPrice\":" + ufmt.Sprintf("%d", mintPrice) + "," +
		"\"maxPerWallet\":" + ufmt.Sprintf("%d", maxPerWallet) + "," +
		"\"totalSupply\":" + ufmt.Sprintf("%d", mintedCount()) + "," +
		"\"instantPool\":" + ufmt.Sprintf("%d", instantPool) + "," +
		"\"rarityPool\":" + ufmt.Sprintf("%d", rarityPool) + "," +
		"\"grandRafflePool\":" + ufmt.Sprintf("%d", grandRafflePool) + "," +
		"\"phase\":\"" + revealPhase() + "\"," +
		"\"instantPrize\":" + ufmt.Sprintf("%d", instantPrize) +
		"}"
}
