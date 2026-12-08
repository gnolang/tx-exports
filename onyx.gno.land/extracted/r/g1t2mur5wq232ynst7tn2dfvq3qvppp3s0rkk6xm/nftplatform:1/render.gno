package nftplatform

import "gno.land/std"

// Render serves a live on-chain Markdown dashboard showing real-time
// GNOT pool sizes, recent instant winners, claimed sets, and raffle
// countdowns directly on gno.land.
func Render(path string) string {
	supply := grc721.TotalSupply()

	md := "# Gno.land Gamified NFT Platform\n\n"
	md += "## Collection Status\n"
	md += "- **Max Supply:** " + std.Itoa(maxSupply) + "\n"
	md += "- **Minted:** " + std.Itoa(supply) + "\n"
	md += "- **Remaining:** " + std.Itoa(maxSupply-supply) + "\n"
	md += "- **Revealed:** " + std.FormatBool(revealed) + "\n\n"

	md += "## Prize Pools (ugnot)\n"
	md += "- **Instant Win Pool:** " + std.Itoa(instantPool) + "\n"
	md += "- **Rarity Hunt Pool:** " + std.Itoa(rarityPool) + "\n"
	md += "- **Grand Raffle Pool:** " + std.Itoa(grandRafflePool) + "\n\n"

	md += "## Raffle Status\n"
	if raffleDrawn {
		md += "- **Status:** Drawn\n"
		md += "- **Winning Ticket IDs:** " + ticketIDsString() + "\n"
	} else if committedHash != nil {
		md += "- **Status:** Seed committed, awaiting reveal\n"
	} else {
		md += "- **Status:** Awaiting seed commit\n"
	}
	md += "\n"

	md += "## Claimed Golden Ticket Sets\n"
	md += "- **Count:** " + std.Itoa(len(claimedSets)) + "\n\n"

	md += "## Mint\n"
	md += "- **Price:** " + std.Itoa(mintPrice) + " ugnot\n"
	md += "- **Max Per Wallet:** " + std.Itoa(maxPerWallet) + "\n"

	return md
}

func ticketIDsString() string {
	if len(winningTicketIDs) == 0 {
		return "none"
	}
	s := ""
	for i, id := range winningTicketIDs {
		if i > 0 {
			s += ", "
		}
		s += std.Itoa(id)
	}
	return s
}
