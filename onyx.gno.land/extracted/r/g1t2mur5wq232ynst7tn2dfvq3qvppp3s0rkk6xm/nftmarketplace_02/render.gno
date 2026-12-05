package nftmarketplace_02

import "strconv"

func Render(_ string) string {
	output := "# Gno NFT Marketplace\n\n"

	if len(collections) > 0 {
		output += "## Collections\n\n"
		for _, c := range collections {
			output += "### " + c.Name + "\n\n"
			output += c.Description + "\n\n"
			output += "ID: `" + c.ID + "`  \n"
			output += "Creator: `" + c.Creator.String() + "`  \n"
			output += "Items: " + strconv.Itoa(c.NFTCount) + "\n\n"
			output += "---\n\n"
		}
	}

	if len(nfts) == 0 {
		return output + "No NFTs have been minted yet.\n"
	}

	for _, nft := range nfts {
		output += "## #" + strconv.Itoa(nft.ID) + " - " + nft.Name + "\n\n"
		if nft.CollectionID != "" {
			output += "Collection: `" + nft.CollectionID + "`  \n"
		}
		output += nft.Description + "\n\n"
		output += "Owner: `" + nft.Owner.String() + "`  \n"
		output += "Creator: `" + nft.Creator.String() + "`  \n"
		if !nft.Approved.IsZero() {
			output += "Approved: `" + nft.Approved.String() + "`  \n"
		}
		output += "Image: " + nft.ImageURI + "  \n"
		output += "Metadata: " + nft.MetadataURI + "  \n"
		if nft.Listed {
			output += "Listed for " + strconv.FormatInt(nft.ListingPrice, 10) + " ugnot.\n"
		} else {
			output += "Not listed.\n"
		}
		output += "\n---\n\n"
	}

	if len(listings) > 0 {
		output += "## Market Listings\n\n"
		for _, l := range listings {
			output += "- Collection `" + l.CollectionID + "` Token #" + strconv.Itoa(l.TokenID) + " listed for " + strconv.FormatInt(l.Price, 10) + " ugnot by `" + l.Seller.String() + "`\n"
		}
		output += "\n"
	}

	output += "## Market Fee\n\n"
	output += "Mode: " + feeMode + "  \n"
	output += "Value: " + strconv.FormatInt(feeValue, 10) + " bps\n"

	return output
}
