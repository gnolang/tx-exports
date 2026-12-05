package nftmarketplace_01

import "strconv"

func Render(_ string) string {
	output := "# Gno NFT Marketplace\n\n"
	if len(nfts) == 0 {
		return output + "No NFTs have been minted yet.\n"
	}

	for _, nft := range nfts {
		output += "## #" + strconv.Itoa(nft.ID) + " - " + nft.Name + "\n\n"
		output += nft.Description + "\n\n"
		output += "Owner: `" + nft.Owner.String() + "`  \n"
		output += "Creator: `" + nft.Creator.String() + "`  \n"
		output += "Image: " + nft.ImageURI + "  \n"
		output += "Metadata: " + nft.MetadataURI + "  \n"
		if nft.Listed {
			output += "Listed for " + strconv.FormatInt(nft.ListingPrice, 10) + " ugnot.\n"
		} else {
			output += "Not listed.\n"
		}
		output += "\n---\n\n"
	}

	return output
}
