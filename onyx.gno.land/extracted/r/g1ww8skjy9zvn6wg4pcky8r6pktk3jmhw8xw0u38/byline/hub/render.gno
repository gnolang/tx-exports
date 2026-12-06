package hub

import (
	"strconv"
	"strings"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/svgcard"
)

// Render serves native gnoweb views for Byline:
//   - ""            : Home feed (stats, creators, latest articles)
//   - "u/<handle>"  : Creator Hub (bio, links, posts, supporter wall)
//   - "p/<postID>"  : Full Markdown article reader + collectible edition details
//   - "c/<tokenID>" : Minted collectible edition receipt + on-chain SVG card
func Render(path string) string {
	path = strings.Trim(path, "/")
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "u/") {
		return renderCreator(strings.TrimPrefix(path, "u/"))
	}
	if strings.HasPrefix(path, "p/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "p/"), 10, 64)
		if err != nil {
			return "# Byline\n\nInvalid post ID."
		}
		return renderPost(id)
	}
	if strings.HasPrefix(path, "c/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "c/"), 10, 64)
		if err != nil {
			return "# Byline\n\nInvalid edition token ID."
		}
		return renderEdition(id)
	}
	return "# Byline\n\nRoute not found. Try `/r/byline/hub:` for the home feed."
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Byline\n\n")
	b.WriteString("On-chain creator hubs, link-in-bio tip jars, and collectible Markdown publishing on Gno.land.\n\n")
	b.WriteString("**Creators:** " + strconv.Itoa(len(creatorOrder)))
	b.WriteString(" | **Articles:** " + strconv.Itoa(len(postOrder)))
	b.WriteString(" | **Editions Collected:** " + strconv.Itoa(len(editionsByID)))
	b.WriteString(" | **Volume:** " + svgcard.FormatGNOT(totalVolumeUgnot) + "\n\n")

	b.WriteString("## Latest Articles\n\n")
	if len(postOrder) == 0 {
		b.WriteString("_No articles published yet._\n\n")
	} else {
		count := 0
		for i := len(postOrder) - 1; i >= 0 && count < 15; i-- {
			p := postsByID[postOrder[i]]
			price := "Free"
			if p.PriceUgnot > 0 {
				price = svgcard.FormatGNOT(p.PriceUgnot)
			}
			supply := strconv.FormatInt(p.MintedCount, 10) + " collected"
			if p.MaxSupply > 0 {
				supply = strconv.FormatInt(p.MintedCount, 10) + "/" + strconv.FormatInt(p.MaxSupply, 10) + " collected"
			}
			b.WriteString("- **[" + p.Title + "](:p/" + strconv.FormatUint(p.ID, 10) + ")** by [@" + p.AuthorHandle + "](:u/" + p.AuthorHandle + ") | " + price + " (" + supply + ")\n")
			count++
		}
		b.WriteString("\n")
	}

	b.WriteString("## Creators\n\n")
	if len(creatorOrder) == 0 {
		b.WriteString("_No creators registered yet._\n")
	} else {
		count := 0
		for i := len(creatorOrder) - 1; i >= 0 && count < 20; i-- {
			prof := profilesByHandle[creatorOrder[i]]
			b.WriteString("- **[@" + prof.Handle + "](:u/" + prof.Handle + ")** (" + prof.DisplayName + ") | " + strconv.Itoa(len(prof.PostIDs)) + " posts | " + svgcard.FormatGNOT(prof.TotalTipsUgnot+prof.TotalSalesUgnot) + " earned\n")
			count++
		}
	}
	return b.String()
}

func renderCreator(handle string) string {
	handle = strings.TrimSpace(strings.ToLower(handle))
	prof, ok := profilesByHandle[handle]
	if !ok {
		return "# Creator Not Found\n\nNo Byline profile exists for `@" + handle + "`."
	}

	var b strings.Builder
	b.WriteString("# " + prof.DisplayName + " (`@" + prof.Handle + "`)\n\n")
	if prof.Bio != "" {
		b.WriteString(prof.Bio + "\n\n")
	}
	b.WriteString("**Address:** `" + prof.Owner.String() + "` | **Posts:** " + strconv.Itoa(len(prof.PostIDs)) + " | **Editions:** " + strconv.Itoa(prof.EditionCount) + " | **Tips:** " + svgcard.FormatGNOT(prof.TotalTipsUgnot) + "\n\n")

	if len(prof.Links) > 0 {
		b.WriteString("## Links\n\n")
		for _, l := range prof.Links {
			b.WriteString("- [" + l.Label + "](" + l.URL + ")\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Published Articles\n\n")
	if len(prof.PostIDs) == 0 {
		b.WriteString("_No articles yet._\n\n")
	} else {
		for i := len(prof.PostIDs) - 1; i >= 0; i-- {
			p, exists := postsByID[prof.PostIDs[i]]
			if !exists {
				continue
			}
			price := "Free"
			if p.PriceUgnot > 0 {
				price = svgcard.FormatGNOT(p.PriceUgnot)
			}
			b.WriteString("- **[" + p.Title + "](:p/" + strconv.FormatUint(p.ID, 10) + ")** (" + price + ", " + strconv.FormatInt(p.MintedCount, 10) + " collected)\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Supporter Wall\n\n")
	tips := tipsByHandle[handle]
	if len(tips) > 0 {
		for i := len(tips) - 1; i >= 0 && i >= len(tips)-15; i-- {
			t := tips[i]
			line := "- **" + svgcard.FormatGNOT(t.AmountUgnot) + "** from `" + svgcard.ShortAddr(t.Sender.String()) + "`"
			if t.Message != "" {
				line += ": \"" + t.Message + "\""
			}
			b.WriteString(line + "\n")
		}
	} else {
		b.WriteString("_No tips yet._\n")
	}
	return b.String()
}

func renderPost(postID uint64) string {
	p, ok := postsByID[postID]
	if !ok {
		return "# Article Not Found\n\nPost #" + strconv.FormatUint(postID, 10) + " does not exist."
	}

	price := "Free Collect"
	if p.PriceUgnot > 0 {
		price = svgcard.FormatGNOT(p.PriceUgnot)
	}
	supply := strconv.FormatInt(p.MintedCount, 10) + " / Open"
	if p.MaxSupply > 0 {
		supply = strconv.FormatInt(p.MintedCount, 10) + " / " + strconv.FormatInt(p.MaxSupply, 10)
	}

	var b strings.Builder
	b.WriteString("# " + p.Title + "\n\n")
	b.WriteString("By [@" + p.AuthorHandle + "](:u/" + p.AuthorHandle + ") | **Edition:** " + supply + " | **Price:** " + price + "\n\n")
	if p.Summary != "" {
		b.WriteString("> " + p.Summary + "\n\n")
	}
	b.WriteString("---\n\n")
	b.WriteString(p.Body + "\n\n")
	b.WriteString("---\n\n")
	b.WriteString("## Recent Collectors\n\n")
	if len(p.EditionIDs) == 0 {
		b.WriteString("_Be the first to collect this edition._\n")
	} else {
		for i := len(p.EditionIDs) - 1; i >= 0 && i >= len(p.EditionIDs)-15; i-- {
			ed, exists := editionsByID[p.EditionIDs[i]]
			if !exists {
				continue
			}
			b.WriteString("- [Edition #" + strconv.FormatInt(ed.Serial, 10) + "](:c/" + strconv.FormatUint(ed.TokenID, 10) + ") by `" + svgcard.ShortAddr(ed.Collector.String()) + "`\n")
		}
	}
	return b.String()
}

func renderEdition(tokenID uint64) string {
	ed, ok := editionsByID[tokenID]
	if !ok {
		return "# Edition Not Found\n\nToken #" + strconv.FormatUint(tokenID, 10) + " does not exist."
	}
	post := postsByID[ed.PostID]

	var b strings.Builder
	b.WriteString("# Collectible Edition #" + strconv.FormatInt(ed.Serial, 10) + "\n\n")
	b.WriteString("Article: **[" + post.Title + "](:p/" + strconv.FormatUint(post.ID, 10) + ")** by [@" + post.AuthorHandle + "](:u/" + post.AuthorHandle + ")\n\n")
	b.WriteString("- **Token ID:** #" + strconv.FormatUint(ed.TokenID, 10) + "\n")
	b.WriteString("- **Collector:** `" + ed.Collector.String() + "`\n")
	b.WriteString("- **Paid:** " + svgcard.FormatGNOT(ed.PaidUgnot) + "\n")
	b.WriteString("- **Block Height:** " + strconv.FormatInt(ed.MintedHeight, 10) + "\n\n")
	b.WriteString("```svg\n")
	b.WriteString(GetEditionSVG(tokenID))
	b.WriteString("\n```\n")
	return b.String()
}



