package nftmarketplace_v2

import "strconv"

func Render(_ string) string {
	output := "# Gno NFT Marketplace\n\n"

	output += "## Collections\n\n"
	if len(collections) == 0 {
		output += "No collections have been created yet.\n\n"
	} else {
		for _, c := range collections {
			output += "- **" + c.Name + "** (`" + c.ID + "`, symbol: " + c.Symbol + ")\n"
			output += "  - Creator: `" + c.Creator.String() + "`\n"
			output += "  - Supply: " + strconv.Itoa(c.Supply) + "\n\n"
		}
	}

	output += "## NFTs\n\n"
	if len(nfts) == 0 {
		return output + "No NFTs have been minted yet.\n"
	}

	for _, nft := range nfts {
		output += "### #" + strconv.Itoa(nft.ID) + " - " + nft.Name + "\n\n"
		output += "Collection: " + nft.CollectionID + "\n\n"
		output += nft.Description + "\n\n"
		output += "Owner: `" + nft.Owner.String() + "`  \n"
		output += "Creator: `" + nft.Creator.String() + "`  \n"
		output += "Image: " + nft.ImageURI + "  \n"
		output += "Metadata: " + nft.MetadataURI + "  \n"
		if nft.RoyaltyBPS > 0 {
			output += "Royalty: " + strconv.FormatInt(nft.RoyaltyBPS, 10) + " bps  \n"
		}
		output += "\n---\n\n"
	}

	return output
}
