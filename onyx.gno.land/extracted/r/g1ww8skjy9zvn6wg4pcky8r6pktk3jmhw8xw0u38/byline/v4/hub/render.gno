package hub

import (
	"encoding/base64"
	"strconv"
	"strings"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/svgcard"
)

// Render serves native gnoweb pages for Byline v4:
//   - ""            -> Protocol overview & recent publications
//   - "graph"       -> Protocol-wide Citation Royalty DAG SVG & flow table
//   - "@handle"     -> Creator Hub (Links, Articles, Supporter Wall)
//   - "post/<id>"   -> Full Markdown Article + Citation Royalty Graph + Collector Notes
//   - "edition/<id>"-> GRC721 Collectible Edition Card & Provenance Proof
func Render(path string) string {
	path = strings.TrimSpace(path)
	if path == "" {
		return renderHome()
	}
	if path == "graph" {
		return renderProtocolGraph()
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
	b.WriteString("# Byline v4\n\n")
	b.WriteString("On-chain Creator Hub, Standard GRC721 Collectible Publishing (AVL Storage), and 2-Hop Citation Royalty Graph on Gno.land. View [Citation Royalty Graph](:graph).\n\n")
	b.WriteString("| Creators | Articles | Editions | Tips | Volume |\n")
	b.WriteString("| :---: | :---: | :---: | :---: | :---: |\n")
	b.WriteString("| " + strconv.Itoa(creatorSeqTree.Size()) +
		" | " + strconv.Itoa(postsTree.Size()) +
		" | " + strconv.Itoa(editionsTree.Size()) +
		" | " + strconv.FormatUint(nextTipID-1, 10) +
		" | " + svgcard.FormatGNOT(totalVolumeUgnot) + " |\n\n")

	b.WriteString("## Creators\n\n")
	if creatorSeqTree.Size() == 0 {
		b.WriteString("_No creators registered yet._\n\n")
	} else {
		creatorSeqTree.ReverseIterate("", "", func(_ string, v any) bool {
			p, ok := getProfile(v.(string))
			if !ok {
				return false
			}
			b.WriteString("- **[" + p.DisplayName + " (: @" + p.Handle + ")](:@" + p.Handle + ")** · " +
				strconv.Itoa(len(p.PostIDs)) + " posts · " +
				svgcard.FormatGNOT(p.TotalSalesUgnot+p.TotalTipsUgnot+p.TotalCitationsUgnot) + " earned\n")
			return false
		})
		b.WriteString("\n")
	}

	b.WriteString("## Latest Articles\n\n")
	if postsTree.Size() == 0 {
		b.WriteString("_No articles published yet._\n")
	} else {
		postsTree.ReverseIterate("", "", func(_ string, v any) bool {
			p := v.(*Post)
			price := "Free"
			if p.PriceUgnot > 0 {
				price = svgcard.FormatGNOT(p.PriceUgnot)
			}
			b.WriteString("### [#" + strconv.FormatUint(p.ID, 10) + " " + p.Title + "](:post/" + strconv.FormatUint(p.ID, 10) + ")\n")
			b.WriteString("By [@" + p.AuthorHandle + "](:@" + p.AuthorHandle + ") · " + price +
				" · " + strconv.FormatInt(p.MintedCount, 10) + " collected · " +
				strconv.Itoa(len(p.CitedPostIDs)) + " citations\n\n")
			return false
		})
	}
	return b.String()
}

func renderCreator(handle string) string {
	p, ok := getProfile(strings.ToLower(handle))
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
		if post, ok2 := getPost(p.PostIDs[i]); ok2 {
			b.WriteString("- [#" + strconv.FormatUint(post.ID, 10) + " " + post.Title + "](:post/" + strconv.FormatUint(post.ID, 10) + ")\n")
		}
	}
	b.WriteString("\n")

	tips := getTipsForHandle(p.Handle)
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
	p, ok := getPost(postID)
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
			if cp, exists := getPost(cid); exists {
				b.WriteString("- Cites [#" + strconv.FormatUint(cp.ID, 10) + " " + cp.Title + "](:post/" + strconv.FormatUint(cp.ID, 10) + ") by `@" + cp.AuthorHandle + "`\n")
			}
		}
		b.WriteString("\n")
	}

	notes := getNotesForPost(postID)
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
		if ed, ok2 := getEdition(tid); ok2 {
			b.WriteString("- [Edition #" + strconv.FormatInt(ed.Serial, 10) + " (Token #" + strconv.FormatUint(tid, 10) + ")](:edition/" + strconv.FormatUint(tid, 10) + ") · Owner `" + svgcard.ShortAddr(ed.Collector.String()) + "`\n")
		}
	}
	return b.String()
}

func renderEdition(tokenID uint64) string {
	ed, ok := getEdition(tokenID)
	if !ok {
		return "# Edition Not Found\n"
	}
	post, _ := getPost(ed.PostID)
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

func renderProtocolGraph() string {
	var b strings.Builder
	b.WriteString("# Byline Citation Royalty Graph\n\n")
	b.WriteString("[Back to Hub](:)\n\n")
	svg := GetProtocolGraphSVG()
	b.WriteString("![Byline Citation Royalty DAG](data:image/svg+xml;base64," + base64.StdEncoding.EncodeToString([]byte(svg)) + ")\n\n")
	b.WriteString("## Citation Flows\n\n")
	hasEdge := false
	postsTree.ReverseIterate("", "", func(_ string, v any) bool {
		p := v.(*Post)
		if len(p.CitedPostIDs) == 0 {
			return false
		}
		hasEdge = true
		b.WriteString("- [#" + strconv.FormatUint(p.ID, 10) + " " + p.Title + "](:post/" + strconv.FormatUint(p.ID, 10) + ") (`@" + p.AuthorHandle + "`) shares **" + svgcard.FormatBpsPercent(p.CitationBps) + "** -> ")
		for i, cid := range p.CitedPostIDs {
			if i > 0 {
				b.WriteString(", ")
			}
			b.WriteString("[#" + strconv.FormatUint(cid, 10) + "](:post/" + strconv.FormatUint(cid, 10) + ")")
		}
		b.WriteString("\n")
		return false
	})
	if !hasEdge {
		b.WriteString("_No citation edges recorded yet._\n")
	}
	return b.String()
}
