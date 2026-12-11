package nftplatform

import (
	"strconv"
)

// Render serves a live on-chain Markdown dashboard. It is read-only.
func Render(path string) string {
	supply := mintedCount()
	remaining := uint64(0)
	if maxSupply > supply {
		remaining = maxSupply - supply
	}

	md := "# Gno.land NFT Gambling\n\n"
	md += "## Collection\n\n"
	md += "- Max supply: " + strconv.FormatUint(maxSupply, 10) + "\n"
	md += "- Minted: " + strconv.FormatUint(supply, 10) + "\n"
	md += "- Remaining: " + strconv.FormatUint(remaining, 10) + "\n"
	md += "- Mint price: " + strconv.FormatUint(mintPrice, 10) + " ugnot\n"
	md += "- Max per wallet: " + strconv.FormatUint(maxPerWallet, 10) + "\n"
	md += "- Minting closed: " + boolString(mintingIsClosed()) + "\n\n"

	md += "## Prize Pools (ugnot)\n\n"
	md += "- Instant win pool: " + strconv.FormatUint(instantPool, 10) + "\n"
	md += "- Rarity / golden set pool: " + strconv.FormatUint(rarityPool, 10) + "\n"
	md += "- Grand raffle pool: " + strconv.FormatUint(grandRafflePool, 10) + "\n\n"

	md += "## Reveal\n\n"
	md += "- Phase: " + revealPhase() + "\n"
	md += "- Seed committed: " + boolString(len(commitHash) == 32) + "\n"
	md += "- Seed revealed: " + boolString(revealed) + "\n\n"

	md += "## Claims\n\n"
	md += "- Golden set claimed: " + boolString(goldenSetClaimed) + "\n"
	md += "- Instant wins claimed: " + strconv.FormatUint(uint64(len(claimedInstantWins)), 10) + "\n\n"

	md += "## Grand Raffle\n\n"
	md += "- Drawn: " + boolString(raffleDrawn) + "\n"
	if raffleDrawn {
		md += "- Winning token IDs: " + WinningTicketIDs() + "\n"
		md += "- Prize claims: " + strconv.FormatUint(raffleClaimedCount, 10) + "/" + strconv.FormatUint(raffleWinnerCnt, 10) + "\n"
	}
	md += "\n"

	if path != "" {
		if tokenID, err := strconv.ParseUint(path, 10, 64); err == nil {
			md += "## Token #" + strconv.FormatUint(tokenID, 10) + "\n\n"
			if !tokenExists(tokenID) {
				md += "Token does not exist.\n"
			} else {
				md += "- Owner: " + GetTokenOwner(tokenID) + "\n"
				md += "- Trait: " + emptyFallback(GetTokenTraits(tokenID), "(hidden)") + "\n"
				md += "- Rarity: " + emptyFallback(GetTokenRarity(tokenID), "(hidden)") + "\n"
				md += "- Mechanic: " + emptyFallback(GetTokenMechanic(tokenID), "(hidden)") + "\n"
				md += "- URI: " + emptyFallback(GetTokenURI(tokenID), "(none)") + "\n"
			}
		}
	}

	md += "\n---\n\n"
	md += "Chain state is the source of truth. Values update as the realm changes.\n"
	return md
}

func emptyFallback(value, fallback string) string {
	if value == "" {
		return fallback
	}
	return value
}
