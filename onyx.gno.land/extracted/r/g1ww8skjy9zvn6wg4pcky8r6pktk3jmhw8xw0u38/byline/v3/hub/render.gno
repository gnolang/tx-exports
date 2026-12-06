package hub

import (
	"strconv"
	"strings"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v3/svgcard"
)

// Render serves native gnoweb pages for Byline v3:
//   - ""            -> Protocol overview & recent publications
//   - "@handle"     -> Creator Hub (Links, Articles, Supporter Wall)
//   - "post/<id>"   -> Full Markdown Article + Citation Royalty Graph + Collector Notes
//   - "edition/<id>"-> GRC721 Collectible Edition Card & Provenance Proof
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return renderHome()
	}
	if strings.HasPrefix(path, "@") {
		return renderCreator(strings.TrimPrefix(path, "@"))
	}
	if strings.HasPrefix(path, "post/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "post/"), 10, 64)
		if err != nil {
			return "# Invalid Post ID\n"
		}
		return renderPost(id)
	}
	if strings.HasPrefix(path, "edition/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "edition/"), 10, 64)
		if err != nil {
			return "# Invalid Edition ID\n"
		}
		return renderEdition(id)
	}
	return "# Not Found\n\nPath `" + path + "` does not exist on Byline.\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Byline v3\n\n")
	b.WriteString("On-chain Creator Hub, GRC721 Collectible Publishing, and Citation Royalty Graph on Gno.land.\n\n")
	b.WriteString("| Creators | Articles | Editions | Tips | Volume |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| " + strconv.Itoa(len(creatorOrder)) +
		" | " + strconv.Itoa(len(postOrder)) +
		" | " + strconv.FormatUint(nextEditionID-1, 10) +
		" | " + strconv.FormatUint(nextTipID-1, 10) +
		" | " + svgcard.FormatGNOT(totalVolumeUgnot) + " |\n\n")

	b.WriteString("## Creators\n\n")
	if len(creatorOrder) == 0 {
		b.WriteString("_No creators registered yet._\n\n")
	} else {
		for i := len(creatorOrder) - 1; i >= 0; i-- {
			p := profilesByHandle[creatorOrder[i]]
			b.WriteString("- **[" + p.DisplayName + " (: @" + p.Handle + ")](:@" + p.Handle + ")** · " +
				strconv.Itoa(len(p.PostIDs)) + " posts · " +
				svgcard.FormatGNOT(p.TotalSalesUgnot+p.TotalTipsUgnot+p.TotalCitationsUgnot) + " earned\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Latest Articles\n\n")
	if len(postOrder) == 0 {
		b.WriteString("_No articles published yet._\n")
	} else {
		for i := len(postOrder) - 1; i >= 0; i-- {
			p := postsByID[postOrder[i]]
			price := "Free"
			if p.PriceUgnot > 0 {
				price = svgcard.FormatGNOT(p.PriceUgnot)
			}
			b.WriteString("### [#" + strconv.FormatUint(p.ID, 10) + " " + p.Title + "](:post/" + strconv.FormatUint(p.ID, 10) + ")\n")
			b.WriteString("By [@" + p.AuthorHandle + "](:@" + p.AuthorHandle + ") · " + price +
				" · " + strconv.FormatInt(p.MintedCount, 10) + " collected · " +
				strconv.Itoa(len(p.CitedPostIDs)) + " citations\n\n")
		}
	}
	return b.String()
}

func renderCreator(handle string) string {
	p, ok := profilesByHandle[strings.ToLower(handle)]
	if !ok {
		return "# Creator Not Found\n\nHandle `@" + handle + "` is not registered.\n"
	}
	var b strings.Builder
	b.WriteString("# " + p.DisplayName + " (`@" + p.Handle + "`)\n\n")
	if p.Bio != "" {
		b.WriteString(p.Bio + "\n\n")
	}
	b.WriteString("Sales: **" + svgcard.FormatGNOT(p.TotalSalesUgnot) + "** · Tips: **" +
		svgcard.FormatGNOT(p.TotalTipsUgnot) + "** · Citation Royalties: **" +
		svgcard.FormatGNOT(p.TotalCitationsUgnot) + "**\n\n")

	if len(p.Links) > 0 {
		b.WriteString("## Links\n\n")
		for _, l := range p.Links {
			b.WriteString("- [" + l.Label + "](" + l.URL + ")\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Articles\n\n")
	for i := len(p.PostIDs) - 1; i >= 0; i-- {
		post := postsByID[p.PostIDs[i]]
		b.WriteString("- [#" + strconv.FormatUint(post.ID, 10) + " " + post.Title + "](:post/" + strconv.FormatUint(post.ID, 10) + ")\n")
	}
	b.WriteString("\n")

	tips := tipsByHandle[p.Handle]
	if len(tips) > 0 {
		b.WriteString("## Supporter Wall\n\n")
		for i := len(tips) - 1; i >= 0; i-- {
			t := tips[i]
			b.WriteString("- **" + svgcard.FormatGNOT(t.AmountUgnot) + "** from `" + svgcard.ShortAddr(t.Sender.String()) + "`")
			if t.Message != "" {
				b.WriteString(": " + t.Message)
			}
			b.WriteString("\n")
		}
	}
	return b.String()
}

func renderPost(postID uint64) string {
	p, ok := postsByID[postID]
	if !ok {
		return "# Post Not Found\n"
	}
	var b strings.Builder
	b.WriteString("# " + p.Title + "\n\n")
	b.WriteString("By [@" + p.AuthorHandle + "](:@" + p.AuthorHandle + ") · Rev v" + strconv.Itoa(p.Version) +
		" · " + strconv.Itoa(p.ReadingMinutes) + " min read · SHA-256 `" + p.ContentHash[:16] + "...`\n\n")
	if p.Summary != "" {
		b.WriteString("> " + p.Summary + "\n\n")
	}
	b.WriteString(p.Body + "\n\n---\n\n")

	if len(p.CitedPostIDs) > 0 {
		b.WriteString("## Citation Royalty Graph (" + svgcard.FormatBpsPercent(p.CitationBps) + " upstream)\n\n")
		for _, cid := range p.CitedPostIDs {
			if cp, exists := postsByID[cid]; exists {
				b.WriteString("- Cites [#" + strconv.FormatUint(cp.ID, 10) + " " + cp.Title + "](:post/" + strconv.FormatUint(cp.ID, 10) + ") by `@" + cp.AuthorHandle + "`\n")
			}
		}
		b.WriteString("\n")
	}

	notes := notesByPost[postID]
	if len(notes) > 0 {
		b.WriteString("## Collector Notes\n\n")
		for i := len(notes) - 1; i >= 0; i-- {
			n := notes[i]
			who := svgcard.ShortAddr(n.Author.String())
			if n.AuthorHandle != "" {
				who = "@" + n.AuthorHandle
			}
			b.WriteString("- **" + who + "**: " + n.Body + "\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Editions (" + strconv.FormatInt(p.MintedCount, 10) + " minted)\n\n")
	for i := len(p.EditionIDs) - 1; i >= 0; i-- {
		tid := p.EditionIDs[i]
		ed := editionsByID[tid]
		b.WriteString("- [Edition #" + strconv.FormatInt(ed.Serial, 10) + " (Token #" + strconv.FormatUint(tid, 10) + ")](:edition/" + strconv.FormatUint(tid, 10) + ") · Owner `" + svgcard.ShortAddr(ed.Collector.String()) + "`\n")
	}
	return b.String()
}

func renderEdition(tokenID uint64) string {
	ed, ok := editionsByID[tokenID]
	if !ok {
		return "# Edition Not Found\n"
	}
	post := postsByID[ed.PostID]
	var b strings.Builder
	b.WriteString("# Byline Edition #" + strconv.FormatInt(ed.Serial, 10) + "\n\n")
	if post != nil {
		b.WriteString("Article: [#" + strconv.FormatUint(post.ID, 10) + " " + post.Title + "](:post/" + strconv.FormatUint(post.ID, 10) + ")\n\n")
	}
	b.WriteString("- **Token ID:** `" + strconv.FormatUint(ed.TokenID, 10) + "`\n")
	b.WriteString("- **Owner:** `" + ed.Collector.String() + "`\n")
	b.WriteString("- **Paid:** " + svgcard.FormatGNOT(ed.PaidUgnot) + "\n")
	b.WriteString("- **Minted Revision:** v" + strconv.Itoa(ed.Version) + "\n")
	b.WriteString("- **Content SHA-256:** `" + ed.ContentHash + "`\n")
	b.WriteString("- **Revision Chain Hash:** `" + ed.ChainHash + "`\n")
	return b.String()
}
