package hub

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/svgcard"
)

var (
	profilesByHandle map[string]*Profile
	creatorOrder     []string
	handleByOwner    map[string]string
	postsByID        map[uint64]*Post
	postOrder        []uint64
	postBySlug       map[string]uint64
	editionsByID     map[uint64]*Edition
	editionsByOwner  map[string][]uint64
	tipsByHandle     map[string][]*Tip

	nextPostID       uint64 = 1
	nextEditionID    uint64 = 1
	nextTipID        uint64 = 1
	totalVolumeUgnot int64
)

func init() {
	resetState()
}

func resetState() {
	profilesByHandle = make(map[string]*Profile)
	creatorOrder = nil
	handleByOwner = make(map[string]string)
	postsByID = make(map[uint64]*Post)
	postOrder = nil
	postBySlug = make(map[string]uint64)
	editionsByID = make(map[uint64]*Edition)
	editionsByOwner = make(map[string][]uint64)
	tipsByHandle = make(map[string][]*Tip)
	nextPostID = 1
	nextEditionID = 1
	nextTipID = 1
	totalVolumeUgnot = 0
}

// RegisterProfile claims a unique creator handle and initializes their Link-in-Bio + Publishing hub.
func RegisterProfile(cur realm, handle, displayName, bio, linksPacked string) {
	caller := cur.Previous().Address()
	handle = validateHandle(handle)

	displayName = strings.TrimSpace(displayName)
	if len(displayName) == 0 || len(displayName) > MaxDisplayNameLen {
		panic("display name must be 1 to 48 characters")
	}
	bio = strings.TrimSpace(bio)
	if len(bio) > MaxBioLen {
		panic("bio exceeds 280 characters")
	}
	links := parseLinks(linksPacked)

	if _, exists := profilesByHandle[handle]; exists {
		panic("handle is already taken")
	}
	if _, exists := handleByOwner[caller.String()]; exists {
		panic("address already owns a Byline profile")
	}

	p := &Profile{
		Handle:        handle,
		Owner:         caller,
		DisplayName:   displayName,
		Bio:           bio,
		Links:         links,
		CreatedHeight: runtime.ChainHeight(),
		CreatedUnix:   time.Now().Unix(),
	}
	profilesByHandle[handle] = p
	creatorOrder = append(creatorOrder, handle)
	handleByOwner[caller.String()] = handle
}

// UpdateProfile updates the caller's display name, bio, and link-in-bio list.
func UpdateProfile(cur realm, displayName, bio, linksPacked string) {
	caller := cur.Previous().Address()
	handle, ok := handleByOwner[caller.String()]
	if !ok {
		panic("profile not found for caller")
	}
	p := profilesByHandle[handle]

	displayName = strings.TrimSpace(displayName)
	if len(displayName) == 0 || len(displayName) > MaxDisplayNameLen {
		panic("display name must be 1 to 48 characters")
	}
	bio = strings.TrimSpace(bio)
	if len(bio) > MaxBioLen {
		panic("bio exceeds 280 characters")
	}

	p.DisplayName = displayName
	p.Bio = bio
	p.Links = parseLinks(linksPacked)
}

// PublishPost publishes an on-chain Markdown article under the caller's profile
// with configurable collectible edition price, supply cap, and optional co-author split.
func PublishPost(
	cur realm,
	slug string,
	title string,
	summary string,
	body string,
	tagsCSV string,
	priceUgnot int64,
	maxSupply int64,
	coAuthorStr string,
	coAuthorBps int64,
) uint64 {
	caller := cur.Previous().Address()
	handle, ok := handleByOwner[caller.String()]
	if !ok {
		panic("register a Byline profile before publishing")
	}
	prof := profilesByHandle[handle]

	slug = validateSlug(slug)
	slugKey := handle + "/" + slug
	if _, exists := postBySlug[slugKey]; exists {
		panic("slug already exists for this creator")
	}

	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > MaxTitleLen {
		panic("title must be 1 to 120 characters")
	}
	summary = strings.TrimSpace(summary)
	if len(summary) > MaxSummaryLen {
		panic("summary exceeds 240 characters")
	}
	body = strings.TrimSpace(body)
	if len(body) == 0 || len(body) > MaxBodyLen {
		panic("body must be 1 to 24000 characters")
	}
	if priceUgnot < 0 {
		panic("price cannot be negative")
	}
	if maxSupply < 0 {
		panic("max supply cannot be negative")
	}

	var coAuthor address
	coAuthorStr = strings.TrimSpace(coAuthorStr)
	if coAuthorStr != "" {
		coAuthor = address(coAuthorStr)
		if !coAuthor.IsValid() {
			panic("invalid co-author address")
		}
		if coAuthor == caller {
			panic("co-author must be different from author")
		}
		if coAuthorBps <= 0 || coAuthorBps > MaxCoAuthorBps {
			panic("co-author split must be between 1 and 5000 bps (50%)")
		}
	} else {
		coAuthorBps = 0
	}

	id := nextPostID
	nextPostID++

	post := &Post{
		ID:            id,
		Slug:          slug,
		AuthorHandle:  handle,
		AuthorAddr:    caller,
		Title:         title,
		Summary:       summary,
		Body:          body,
		Tags:          parseTags(tagsCSV),
		PriceUgnot:    priceUgnot,
		MaxSupply:     maxSupply,
		CoAuthor:      coAuthor,
		CoAuthorBps:   coAuthorBps,
		CreatedHeight: runtime.ChainHeight(),
		CreatedUnix:   time.Now().Unix(),
	}

	postsByID[id] = post
	postOrder = append(postOrder, id)
	postBySlug[slugKey] = id
	prof.PostIDs = append(prof.PostIDs, id)
	return id
}

// TipCreator sends 100% of attached ugnot directly to a creator and posts a supporter note.
func TipCreator(cur realm, handle, message string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls accepted for coin transfers")
	}
	caller := cur.Previous().Address()
	handle = strings.TrimSpace(strings.ToLower(handle))

	prof, ok := profilesByHandle[handle]
	if !ok {
		panic("creator handle not found")
	}

	message = strings.TrimSpace(message)
	if len(message) > MaxTipMsgLen {
		panic("tip message exceeds 200 characters")
	}

	sent := unsafe.OriginSend()
	amt := sent.AmountOf(DefaultDenom)
	if amt <= 0 {
		panic("attach ugnot to send a tip")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if b.GetCoin(realmAddr, DefaultDenom) < amt {
		panic("insufficient ugnot received by realm")
	}
	b.SendCoins(realmAddr, prof.Owner, chain.NewCoins(chain.NewCoin(DefaultDenom, amt)))

	tipID := nextTipID
	nextTipID++

	tip := &Tip{
		ID:            tipID,
		CreatorHandle: handle,
		Sender:        caller,
		AmountUgnot:   amt,
		Message:       message,
		CreatedHeight: runtime.ChainHeight(),
		CreatedUnix:   time.Now().Unix(),
	}

	tipsByHandle[handle] = append(tipsByHandle[handle], tip)
	prof.TotalTipsUgnot += amt
	prof.TipCount++
	totalVolumeUgnot += amt
	return tipID
}

// CollectPost mints an on-chain collectible edition receipt for an article.
// Paid editions automatically split revenue across author, optional co-author,
// and optional referrer (5%), refunding any excess ugnot back to the collector.
func CollectPost(cur realm, postID uint64, referrerStr string) uint64 {
	caller := cur.Previous().Address()
	post, ok := postsByID[postID]
	if !ok {
		panic("post not found")
	}

	if post.MaxSupply > 0 && post.MintedCount >= post.MaxSupply {
		panic("edition is sold out")
	}

	var referrer address
	referrerStr = strings.TrimSpace(referrerStr)
	if referrerStr != "" {
		cand := address(referrerStr)
		if cand.IsValid() && cand != caller && cand != post.AuthorAddr && cand != post.CoAuthor {
			referrer = cand
		}
	}

	paid := post.PriceUgnot
	if paid > 0 {
		if !cur.Previous().IsUserCall() {
			panic("only direct user calls accepted for paid editions")
		}
		sent := unsafe.OriginSend()
		sentAmt := sent.AmountOf(DefaultDenom)
		if sentAmt < paid {
			panic("insufficient ugnot attached for edition price")
		}

		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		realmAddr := cur.Address()
		if b.GetCoin(realmAddr, DefaultDenom) < sentAmt {
			panic("insufficient ugnot received by realm")
		}

		remaining := paid
		// 1. Optional 5% referrer reward
		if referrer != "" {
			refAmt := (paid * ReferrerFeeBps) / BpsDenominator
			if refAmt > 0 {
				b.SendCoins(realmAddr, referrer, chain.NewCoins(chain.NewCoin(DefaultDenom, refAmt)))
				remaining -= refAmt
			}
		}
		// 2. Optional co-author split
		if post.CoAuthor != "" && post.CoAuthorBps > 0 {
			coAmt := (remaining * post.CoAuthorBps) / BpsDenominator
			if coAmt > 0 {
				b.SendCoins(realmAddr, post.CoAuthor, chain.NewCoins(chain.NewCoin(DefaultDenom, coAmt)))
				remaining -= coAmt
			}
		}
		// 3. Primary author receives remainder
		if remaining > 0 {
			b.SendCoins(realmAddr, post.AuthorAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, remaining)))
		}
		// 4. Refund any excess ugnot to collector
		excess := sentAmt - paid
		if excess > 0 {
			b.SendCoins(realmAddr, caller, chain.NewCoins(chain.NewCoin(DefaultDenom, excess)))
		}
	}

	tokenID := nextEditionID
	nextEditionID++
	post.MintedCount++
	post.TotalEarnedUgnot += paid

	ed := &Edition{
		TokenID:      tokenID,
		PostID:       postID,
		Serial:       post.MintedCount,
		Collector:    caller,
		PaidUgnot:    paid,
		Referrer:     referrer,
		MintedHeight: runtime.ChainHeight(),
		MintedUnix:   time.Now().Unix(),
	}

	editionsByID[tokenID] = ed
	post.EditionIDs = append(post.EditionIDs, tokenID)
	editionsByOwner[caller.String()] = append(editionsByOwner[caller.String()], tokenID)

	if prof, exists := profilesByHandle[post.AuthorHandle]; exists {
		prof.EditionCount++
		prof.TotalSalesUgnot += paid
	}
	totalVolumeUgnot += paid
	return tokenID
}

// --- Composable Read / Query API ---

// ResolveHandle lets any other Gno realm resolve a Byline handle to an address in one call.
func ResolveHandle(handle string) address {
	p, ok := profilesByHandle[strings.TrimSpace(strings.ToLower(handle))]
	if !ok {
		return ""
	}
	return p.Owner
}

// ResolveAddress lets any other Gno realm look up a wallet's Byline handle.
func ResolveAddress(addr address) string {
	return handleByOwner[addr.String()]
}

// GetStatsJSON returns global hub statistics as JSON.
func GetStatsJSON() string {
	var b strings.Builder
	b.WriteString(`{"creators":`)
	b.WriteString(strconv.Itoa(len(creatorOrder)))
	b.WriteString(`,"posts":`)
	b.WriteString(strconv.Itoa(len(postOrder)))
	b.WriteString(`,"editions":`)
	b.WriteString(strconv.Itoa(len(editionsByID)))
	b.WriteString(`,"tips":`)
	b.WriteString(strconv.FormatUint(nextTipID-1, 10))
	b.WriteString(`,"totalVolumeUgnot":`)
	b.WriteString(strconv.FormatInt(totalVolumeUgnot, 10))
	b.WriteByte('}')
	return b.String()
}

// ListCreatorsJSON returns paginated creator profiles as a JSON array (newest first).
func ListCreatorsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	var b strings.Builder
	b.WriteByte('[')
	written := 0
	total := len(creatorOrder)
	for i := total - 1 - offset; i >= 0 && written < limit; i-- {
		p := profilesByHandle[creatorOrder[i]]
		if written > 0 {
			b.WriteByte(',')
		}
		b.WriteString(marshalProfileSummaryJSON(p))
		written++
	}
	b.WriteByte(']')
	return b.String()
}

// GetCreatorJSON returns a creator's profile, posts, and supporter wall tips as JSON.
func GetCreatorJSON(handle string) string {
	handle = strings.TrimSpace(strings.ToLower(handle))
	prof, ok := profilesByHandle[handle]
	if !ok {
		return `{"error":"creator not found"}`
	}

	var b strings.Builder
	b.WriteString(`{"profile":`)
	b.WriteString(marshalProfileSummaryJSON(prof))
	b.WriteString(`,"posts":[`)
	written := 0
	for i := len(prof.PostIDs) - 1; i >= 0; i-- {
		post, exists := postsByID[prof.PostIDs[i]]
		if !exists {
			continue
		}
		if written > 0 {
			b.WriteByte(',')
		}
		b.WriteString(marshalPostJSON(post, false))
		written++
	}
	b.WriteString(`],"tips":[`)
	tips := tipsByHandle[handle]
	tWritten := 0
	for i := len(tips) - 1; i >= 0 && tWritten < 20; i-- {
		if tWritten > 0 {
			b.WriteByte(',')
		}
		b.WriteString(marshalTipJSON(tips[i]))
		tWritten++
	}
	b.WriteString(`]}`)
	return b.String()
}

// ListPostsJSON returns newest articles across all creators as a JSON array.
func ListPostsJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 50 {
		limit = 20
	}
	var b strings.Builder
	b.WriteByte('[')
	written := 0
	total := len(postOrder)
	for i := total - 1 - offset; i >= 0 && written < limit; i-- {
		post := postsByID[postOrder[i]]
		if written > 0 {
			b.WriteByte(',')
		}
		b.WriteString(marshalPostJSON(post, false))
		written++
	}
	b.WriteByte(']')
	return b.String()
}

// GetPostJSON returns a full Markdown article and recent collectible editions.
func GetPostJSON(postID uint64) string {
	post, ok := postsByID[postID]
	if !ok {
		return `{"error":"post not found"}`
	}

	var b strings.Builder
	b.WriteString(`{"post":`)
	b.WriteString(marshalPostJSON(post, true))
	b.WriteString(`,"editions":[`)
	written := 0
	for i := len(post.EditionIDs) - 1; i >= 0 && written < 25; i-- {
		ed, exists := editionsByID[post.EditionIDs[i]]
		if !exists {
			continue
		}
		if written > 0 {
			b.WriteByte(',')
		}
		b.WriteString(marshalEditionJSON(ed))
		written++
	}
	b.WriteString(`]}`)
	return b.String()
}

// GetEditionSVG returns the deterministic on-chain SVG collectible card for a minted edition.
func GetEditionSVG(tokenID uint64) string {
	ed, ok := editionsByID[tokenID]
	if !ok {
		return ""
	}
	post, ok := postsByID[ed.PostID]
	if !ok {
		return ""
	}
	return svgcard.RenderEditionCard(svgcard.EditionCardOptions{
		TokenID:       ed.TokenID,
		Title:         post.Title,
		AuthorHandle:  post.AuthorHandle,
		Slug:          post.Slug,
		Serial:        ed.Serial,
		MaxSupply:     post.MaxSupply,
		PriceUgnot:    ed.PaidUgnot,
		CollectorAddr: ed.Collector.String(),
		BlockHeight:   ed.MintedHeight,
	})
}

// GetCollectorEditionsJSON returns all editions owned by a wallet address.
func GetCollectorEditionsJSON(addrStr string) string {
	ids := editionsByOwner[strings.TrimSpace(addrStr)]
	if len(ids) == 0 {
		return "[]"
	}
	var b strings.Builder
	b.WriteByte('[')
	written := 0
	for i := len(ids) - 1; i >= 0; i-- {
		ed, exists := editionsByID[ids[i]]
		if !exists {
			continue
		}
		post := postsByID[ed.PostID]
		if written > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"edition":`)
		b.WriteString(marshalEditionJSON(ed))
		b.WriteString(`,"postTitle":`)
		b.WriteString(jsonStr(post.Title))
		b.WriteString(`,"authorHandle":`)
		b.WriteString(jsonStr(post.AuthorHandle))
		b.WriteString(`,"slug":`)
		b.WriteString(jsonStr(post.Slug))
		b.WriteString(`,"maxSupply":`)
		b.WriteString(strconv.FormatInt(post.MaxSupply, 10))
		b.WriteByte('}')
		written++
	}
	b.WriteByte(']')
	return b.String()
}

