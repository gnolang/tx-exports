package hub

import (
	"strconv"
	"strings"
	"time"
)

func escJSON(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		default:
			if c < 0x20 {
				continue
			}
			b.WriteByte(c)
		}
	}
	return b.String()
}

func q(s string) string {
	return `"` + escJSON(s) + `"`
}

func uint64SliceJSON(ids []uint64) string {
	var b strings.Builder
	b.WriteByte('[')
	for i, id := range ids {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(strconv.FormatUint(id, 10))
	}
	b.WriteByte(']')
	return b.String()
}

func profileJSON(p *Profile) string {
	var b strings.Builder
	b.WriteString(`{"handle":` + q(p.Handle))
	b.WriteString(`,"owner":` + q(p.Owner.String()))
	b.WriteString(`,"displayName":` + q(p.DisplayName))
	b.WriteString(`,"bio":` + q(p.Bio))
	b.WriteString(`,"createdHeight":` + strconv.FormatInt(p.CreatedHeight, 10))
	b.WriteString(`,"createdUnix":` + strconv.FormatInt(p.CreatedUnix, 10))
	b.WriteString(`,"postCount":` + strconv.Itoa(len(p.PostIDs)))
	b.WriteString(`,"editionCount":` + strconv.Itoa(p.EditionCount))
	b.WriteString(`,"tipCount":` + strconv.Itoa(p.TipCount))
	b.WriteString(`,"totalTipsUgnot":` + strconv.FormatInt(p.TotalTipsUgnot, 10))
	b.WriteString(`,"totalSalesUgnot":` + strconv.FormatInt(p.TotalSalesUgnot, 10))
	b.WriteString(`,"totalCitationsUgnot":` + strconv.FormatInt(p.TotalCitationsUgnot, 10))
	b.WriteString(`,"totalMembershipUgnot":` + strconv.FormatInt(p.TotalMembershipUgnot, 10))
	b.WriteString(`,"followerCount":` + strconv.Itoa(p.FollowerCount))
	b.WriteString(`,"memberCount":` + strconv.Itoa(p.MemberCount))
	b.WriteString(`,"pinnedPostId":` + strconv.FormatUint(p.PinnedPostID, 10))
	b.WriteString(`,"membershipTitle":` + q(p.MembershipTitle))
	b.WriteString(`,"membershipPriceUgnot":` + strconv.FormatInt(p.MembershipPriceUgnot, 10))
	b.WriteString(`,"membershipDurationDays":` + strconv.FormatInt(p.MembershipDurationDays, 10))
	b.WriteString(`,"links":[`)
	for i, l := range p.Links {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"label":` + q(l.Label) + `,"url":` + q(l.URL) + `}`)
	}
	b.WriteString(`]}`)
	return b.String()
}

func postJSON(p *Post, includeBody bool) string {
	var b strings.Builder
	b.WriteString(`{"id":` + strconv.FormatUint(p.ID, 10))
	b.WriteString(`,"slug":` + q(p.Slug))
	b.WriteString(`,"authorHandle":` + q(p.AuthorHandle))
	b.WriteString(`,"authorAddr":` + q(p.AuthorAddr.String()))
	b.WriteString(`,"title":` + q(p.Title))
	b.WriteString(`,"summary":` + q(p.Summary))
	if includeBody {
		b.WriteString(`,"body":` + q(p.Body))
	}
	b.WriteString(`,"tags":[`)
	for i, t := range p.Tags {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(q(t))
	}
	b.WriteString(`]`)
	b.WriteString(`,"wordCount":` + strconv.Itoa(p.WordCount))
	b.WriteString(`,"readingMinutes":` + strconv.Itoa(p.ReadingMinutes))
	b.WriteString(`,"priceUgnot":` + strconv.FormatInt(p.PriceUgnot, 10))
	b.WriteString(`,"maxSupply":` + strconv.FormatInt(p.MaxSupply, 10))
	b.WriteString(`,"maxPerWallet":` + strconv.FormatInt(p.MaxPerWallet, 10))
	b.WriteString(`,"collectUntilUnix":` + strconv.FormatInt(p.CollectUntilUnix, 10))
	b.WriteString(`,"collectClosed":` + strconv.FormatBool(p.CollectClosed))
	b.WriteString(`,"memberFreeCollect":` + strconv.FormatBool(p.MemberFreeCollect))
	b.WriteString(`,"mintedCount":` + strconv.FormatInt(p.MintedCount, 10))
	b.WriteString(`,"totalEarnedUgnot":` + strconv.FormatInt(p.TotalEarnedUgnot, 10))
	b.WriteString(`,"citationEarnedUgnot":` + strconv.FormatInt(p.CitationEarnedUgnot, 10))
	b.WriteString(`,"coAuthor":` + q(p.CoAuthor.String()))
	b.WriteString(`,"coAuthorBps":` + strconv.FormatInt(p.CoAuthorBps, 10))
	b.WriteString(`,"citedPostIds":` + uint64SliceJSON(p.CitedPostIDs))
	b.WriteString(`,"citationBps":` + strconv.FormatInt(p.CitationBps, 10))
	b.WriteString(`,"citedByPostIds":` + uint64SliceJSON(p.CitedByPostIDs))
	b.WriteString(`,"noteCount":` + strconv.Itoa(countNotesForPost(p.ID)))
	b.WriteString(`,"version":` + strconv.Itoa(p.Version))
	b.WriteString(`,"contentHash":` + q(p.ContentHash))
	b.WriteString(`,"chainHash":` + q(p.ChainHash))
	if includeBody {
		b.WriteString(`,"revisions":[`)
		for i, rev := range p.Revisions {
			if i > 0 {
				b.WriteByte(',')
			}
			b.WriteString(`{"version":` + strconv.Itoa(rev.Version) +
				`,"title":` + q(rev.Title) +
				`,"summary":` + q(rev.Summary) +
				`,"contentHash":` + q(rev.ContentHash) +
				`,"chainHash":` + q(rev.ChainHash) +
				`,"updatedHeight":` + strconv.FormatInt(rev.UpdatedHeight, 10) +
				`,"updatedUnix":` + strconv.FormatInt(rev.UpdatedUnix, 10) + `}`)
		}
		b.WriteByte(']')
	}
	b.WriteString(`,"createdHeight":` + strconv.FormatInt(p.CreatedHeight, 10))
	b.WriteString(`,"createdUnix":` + strconv.FormatInt(p.CreatedUnix, 10))
	b.WriteString(`,"coverUrl":` + q(p.CoverURL))
	b.WriteString(`,"seriesSlug":` + q(p.SeriesSlug))
	b.WriteString(`,"pinnedNoteId":` + strconv.FormatUint(p.PinnedNoteID, 10))
	b.WriteByte('}')
	return b.String()
}

func editionJSON(ed *Edition) string {
	post, _ := getPost(ed.PostID)
	title := ""
	handle := ""
	slug := ""
	maxSupply := int64(0)
	if post != nil {
		title = post.Title
		handle = post.AuthorHandle
		slug = post.Slug
		maxSupply = post.MaxSupply
	}
	var b strings.Builder
	b.WriteString(`{"tokenId":` + strconv.FormatUint(ed.TokenID, 10))
	b.WriteString(`,"postId":` + strconv.FormatUint(ed.PostID, 10))
	b.WriteString(`,"serial":` + strconv.FormatInt(ed.Serial, 10))
	b.WriteString(`,"maxSupply":` + strconv.FormatInt(maxSupply, 10))
	b.WriteString(`,"title":` + q(title))
	b.WriteString(`,"authorHandle":` + q(handle))
	b.WriteString(`,"slug":` + q(slug))
	b.WriteString(`,"minter":` + q(ed.Minter.String()))
	b.WriteString(`,"collector":` + q(ed.Collector.String()))
	b.WriteString(`,"paidUgnot":` + strconv.FormatInt(ed.PaidUgnot, 10))
	b.WriteString(`,"referrer":` + q(ed.Referrer.String()))
	b.WriteString(`,"version":` + strconv.Itoa(ed.Version))
	b.WriteString(`,"contentHash":` + q(ed.ContentHash))
	b.WriteString(`,"chainHash":` + q(ed.ChainHash))
	b.WriteString(`,"mintedHeight":` + strconv.FormatInt(ed.MintedHeight, 10))
	b.WriteString(`,"mintedUnix":` + strconv.FormatInt(ed.MintedUnix, 10))
	b.WriteByte('}')
	return b.String()
}

func tipJSON(t *Tip) string {
	var b strings.Builder
	b.WriteString(`{"id":` + strconv.FormatUint(t.ID, 10))
	b.WriteString(`,"creatorHandle":` + q(t.CreatorHandle))
	b.WriteString(`,"sender":` + q(t.Sender.String()))
	b.WriteString(`,"amountUgnot":` + strconv.FormatInt(t.AmountUgnot, 10))
	b.WriteString(`,"message":` + q(t.Message))
	b.WriteString(`,"createdHeight":` + strconv.FormatInt(t.CreatedHeight, 10))
	b.WriteString(`,"createdUnix":` + strconv.FormatInt(t.CreatedUnix, 10))
	b.WriteByte('}')
	return b.String()
}

func noteJSON(n *Note) string {
	var b strings.Builder
	b.WriteString(`{"id":` + strconv.FormatUint(n.ID, 10))
	b.WriteString(`,"postId":` + strconv.FormatUint(n.PostID, 10))
	b.WriteString(`,"parentNoteId":` + strconv.FormatUint(n.ParentNoteID, 10))
	b.WriteString(`,"author":` + q(n.Author.String()))
	b.WriteString(`,"authorHandle":` + q(n.AuthorHandle))
	b.WriteString(`,"quote":` + q(n.Quote))
	b.WriteString(`,"body":` + q(n.Body))
	b.WriteString(`,"createdHeight":` + strconv.FormatInt(n.CreatedHeight, 10))
	b.WriteString(`,"createdUnix":` + strconv.FormatInt(n.CreatedUnix, 10))
	b.WriteByte('}')
	return b.String()
}

// --- Public JSON Query API ---

func GetStatsJSON() string {
	return `{"creators":` + strconv.Itoa(creatorSeqTree.Size()) +
		`,"posts":` + strconv.Itoa(postsTree.Size()) +
		`,"editions":` + strconv.Itoa(editionsTree.Size()) +
		`,"tips":` + strconv.FormatUint(nextTipID-1, 10) +
		`,"notes":` + strconv.FormatUint(nextNoteID-1, 10) +
		`,"totalVolumeUgnot":` + strconv.FormatInt(totalVolumeUgnot, 10) + `}`
}

func ListCreatorsJSON() string {
	var b strings.Builder
	b.WriteByte('[')
	first := true
	creatorSeqTree.ReverseIterate("", "", func(_ string, v any) bool {
		if p, ok := getProfile(v.(string)); ok {
			if !first {
				b.WriteByte(',')
			}
			first = false
			b.WriteString(profileJSON(p))
		}
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func GetProfileJSON(handle string) string {
	h := strings.ToLower(strings.TrimSpace(handle))
	p, ok := getProfile(h)
	if !ok {
		return "null"
	}
	return profileJSON(p)
}

func ListPostsJSON(limit int) string {
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	var b strings.Builder
	b.WriteByte('[')
	count := 0
	postsTree.ReverseIterate("", "", func(_ string, v any) bool {
		if count >= limit {
			return true
		}
		if count > 0 {
			b.WriteByte(',')
		}
		b.WriteString(postJSON(v.(*Post), false))
		count++
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func GetPostJSON(postID uint64) string {
	p, ok := getPost(postID)
	if !ok {
		return "null"
	}
	return postJSON(p, true)
}

func GetCreatorPostsJSON(handle string) string {
	h := strings.ToLower(strings.TrimSpace(handle))
	prof, ok := getProfile(h)
	if !ok {
		return "[]"
	}
	var b strings.Builder
	b.WriteByte('[')
	for i := len(prof.PostIDs) - 1; i >= 0; i-- {
		if i < len(prof.PostIDs)-1 {
			b.WriteByte(',')
		}
		if p, ok2 := getPost(prof.PostIDs[i]); ok2 {
			b.WriteString(postJSON(p, false))
		}
	}
	b.WriteByte(']')
	return b.String()
}

func GetCreatorTipsJSON(handle string) string {
	h := strings.ToLower(strings.TrimSpace(handle))
	tips := getTipsForHandle(h)
	var b strings.Builder
	b.WriteByte('[')
	for i := len(tips) - 1; i >= 0; i-- {
		if i < len(tips)-1 {
			b.WriteByte(',')
		}
		b.WriteString(tipJSON(tips[i]))
	}
	b.WriteByte(']')
	return b.String()
}

func GetPostNotesJSON(postID uint64) string {
	notes := getNotesForPost(postID)
	var b strings.Builder
	b.WriteByte('[')
	for i := len(notes) - 1; i >= 0; i-- {
		if i < len(notes)-1 {
			b.WriteByte(',')
		}
		b.WriteString(noteJSON(notes[i]))
	}
	b.WriteByte(']')
	return b.String()
}

func GetCollectorEditionsJSON(addrStr string) string {
	ids := ownerEditionIDs(strings.TrimSpace(addrStr))
	var b strings.Builder
	b.WriteByte('[')
	wrote := 0
	for i := len(ids) - 1; i >= 0; i-- {
		if ed, ok := getEdition(ids[i]); ok {
			if wrote > 0 {
				b.WriteByte(',')
			}
			b.WriteString(editionJSON(ed))
			wrote++
		}
	}
	b.WriteByte(']')
	return b.String()
}

// VerifyEditionJSON returns cryptographic SHA-256 & revision hash-chain proof for an edition.
func VerifyEditionJSON(tokenID uint64) string {
	ed, ok := getEdition(tokenID)
	if !ok {
		return `{"valid":false,"error":"edition not found"}`
	}
	post, ok := getPost(ed.PostID)
	if !ok {
		return `{"valid":false,"error":"parent post not found"}`
	}
	matchesRev := false
	for _, r := range post.Revisions {
		if r.Version == ed.Version && r.ContentHash == ed.ContentHash && r.ChainHash == ed.ChainHash {
			matchesRev = true
			break
		}
	}
	return `{"valid":` + strconv.FormatBool(matchesRev) +
		`,"tokenId":` + strconv.FormatUint(ed.TokenID, 10) +
		`,"postId":` + strconv.FormatUint(ed.PostID, 10) +
		`,"owner":` + q(ed.Collector.String()) +
		`,"minter":` + q(ed.Minter.String()) +
		`,"mintedVersion":` + strconv.Itoa(ed.Version) +
		`,"latestVersion":` + strconv.Itoa(post.Version) +
		`,"mintedHash":` + q(ed.ContentHash) +
		`,"currentHash":` + q(post.ContentHash) +
		`,"chainHash":` + q(ed.ChainHash) +
		`,"citedPostIds":` + uint64SliceJSON(post.CitedPostIDs) + `}`
}

func GetFollowingHandlesJSON(followerAddr string) string {
	handles := getFollowingHandles(strings.TrimSpace(followerAddr))
	var b strings.Builder
	b.WriteByte('[')
	for i, h := range handles {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(q(h))
	}
	b.WriteByte(']')
	return b.String()
}

func GetPostCollectorsJSON(postID uint64) string {
	post, ok := getPost(postID)
	if !ok {
		return "[]"
	}
	var b strings.Builder
	b.WriteByte('[')
	wrote := 0
	for i := len(post.EditionIDs) - 1; i >= 0; i-- {
		ed, ok2 := getEdition(post.EditionIDs[i])
		if !ok2 {
			continue
		}
		if wrote > 0 {
			b.WriteByte(',')
		}
		wrote++
		cHandle, _ := getHandleByOwner(ed.Collector.String())
		b.WriteString(`{"tokenId":` + strconv.FormatUint(ed.TokenID, 10) +
			`,"serial":` + strconv.FormatInt(ed.Serial, 10) +
			`,"collector":` + q(ed.Collector.String()) +
			`,"collectorHandle":` + q(cHandle) +
			`,"minter":` + q(ed.Minter.String()) +
			`,"paidUgnot":` + strconv.FormatInt(ed.PaidUgnot, 10) +
			`,"version":` + strconv.Itoa(ed.Version) +
			`,"mintedHeight":` + strconv.FormatInt(ed.MintedHeight, 10) +
			`,"mintedUnix":` + strconv.FormatInt(ed.MintedUnix, 10) + `}`)
	}
	b.WriteByte(']')
	return b.String()
}


func seriesJSON(s *Series) string {
	var b strings.Builder
	b.WriteString(`{"id":` + strconv.FormatUint(s.ID, 10))
	b.WriteString(`,"slug":` + q(s.Slug))
	b.WriteString(`,"title":` + q(s.Title))
	b.WriteString(`,"description":` + q(s.Description))
	b.WriteString(`,"authorAddr":` + q(s.AuthorAddr.String()))
	b.WriteString(`,"authorHandle":` + q(s.AuthorHandle))
	b.WriteString(`,"postIds":` + uint64SliceJSON(s.PostIDs))
	b.WriteString(`,"createdUnix":` + strconv.FormatInt(s.CreatedUnix, 10))
	b.WriteByte('}')
	return b.String()
}

func ListSeriesJSON(authorHandle string, limit, offset int) string {
	authorFilter := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(authorHandle, "@")))
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	if offset < 0 {
		offset = 0
	}

	all := getAllSeriesOrdered()
	var filtered []*Series
	for i := len(all) - 1; i >= 0; i-- {
		s := all[i]
		if authorFilter != "" && s.AuthorHandle != authorFilter {
			continue
		}
		filtered = append(filtered, s)
	}

	var b strings.Builder
	b.WriteByte('[')
	wrote := 0
	for i := offset; i < len(filtered) && wrote < limit; i++ {
		if wrote > 0 {
			b.WriteByte(',')
		}
		b.WriteString(seriesJSON(filtered[i]))
		wrote++
	}
	b.WriteByte(']')
	return b.String()
}

func GetSeriesJSON(slug string) string {
	clean := strings.ToLower(strings.TrimSpace(slug))
	s, ok := getSeries(clean)
	if !ok {
		return "null"
	}
	return seriesJSON(s)
}


func GetCreatorMembersJSON(handle string) string {
	clean := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(handle, "@")))
	members := getMembersForHandle(clean)
	now := time.Now().Unix()
	var b strings.Builder
	b.WriteByte('[')
	wrote := 0
	for _, m := range members {
		if m.ExpiresUnix <= now {
			continue
		}
		if wrote > 0 {
			b.WriteByte(',')
		}
		wrote++
		mHandle := m.MemberHandle
		if h, ok := getHandleByOwner(m.Member.String()); ok && h != "" {
			mHandle = h
		}
		b.WriteString(`{"handle":` + q(m.Handle) +
			`,"member":` + q(m.Member.String()) +
			`,"memberHandle":` + q(mHandle) +
			`,"expiresUnix":` + strconv.FormatInt(m.ExpiresUnix, 10) +
			`,"paidUgnot":` + strconv.FormatInt(m.PaidUgnot, 10) +
			`,"joinedUnix":` + strconv.FormatInt(m.JoinedUnix, 10) + `}`)
	}
	b.WriteByte(']')
	return b.String()
}

func GetFollowersJSON(handle string) string {
	clean := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(handle, "@")))
	addrs := getFollowersForHandle(clean)
	var b strings.Builder
	b.WriteByte('[')
	for i, addr := range addrs {
		if i > 0 {
			b.WriteByte(',')
		}
		fHandle, _ := getHandleByOwner(addr)
		b.WriteString(`{"addr":` + q(addr) + `,"handle":` + q(fHandle) + `}`)
	}
	b.WriteByte(']')
	return b.String()
}
