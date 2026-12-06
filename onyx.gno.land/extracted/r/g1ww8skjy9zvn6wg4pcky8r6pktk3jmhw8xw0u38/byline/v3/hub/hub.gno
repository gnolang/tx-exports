package hub

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v3/mdproof"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v3/splits"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v3/svgcard"
)

var (
	profilesByHandle   map[string]*Profile
	creatorOrder       []string
	handleByOwner      map[string]string
	postsByID          map[uint64]*Post
	postOrder          []uint64
	postBySlug         map[string]uint64
	editionsByID       map[uint64]*Edition
	editionsByOwner    map[string][]uint64
	tokenApprovals     map[uint64]address
	operatorApprovals  map[string]map[string]bool
	tipsByHandle       map[string][]*Tip
	supportersByHandle map[string]map[string]bool
	notesByPost        map[uint64][]*Note

	nextPostID       uint64 = 1
	nextEditionID    uint64 = 1
	nextTipID        uint64 = 1
	nextNoteID       uint64 = 1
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
	tokenApprovals = make(map[uint64]address)
	operatorApprovals = make(map[string]map[string]bool)
	tipsByHandle = make(map[string][]*Tip)
	supportersByHandle = make(map[string]map[string]bool)
	notesByPost = make(map[uint64][]*Note)
	nextPostID = 1
	nextEditionID = 1
	nextTipID = 1
	nextNoteID = 1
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

	chain.Emit(
		"ProfileRegistered",
		"handle", handle,
		"owner", caller.String(),
		"displayName", displayName,
	)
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

	chain.Emit(
		"ProfileUpdated",
		"handle", handle,
		"owner", caller.String(),
	)
}

// PublishPost publishes an on-chain Markdown article under the caller's profile.
// Automatically detects [[cite:N]] / byline://post/N citations in the body and
// allocates DefaultCitationBps (10%) royalty split when upstream citations are present.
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
	return publishPostInternal(
		cur.Previous().Address(),
		slug, title, summary, body, tagsCSV,
		priceUgnot, maxSupply, coAuthorStr, coAuthorBps,
		"", DefaultCitationBps,
	)
}

// PublishPostWithCitations publishes an article with explicit cited post IDs (CSV)
// and a custom citation royalty pool (0 to 2000 bps = 0% to 20%).
func PublishPostWithCitations(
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
	citedPostIDsCSV string,
	citationBps int64,
) uint64 {
	return publishPostInternal(
		cur.Previous().Address(),
		slug, title, summary, body, tagsCSV,
		priceUgnot, maxSupply, coAuthorStr, coAuthorBps,
		citedPostIDsCSV, citationBps,
	)
}

func publishPostInternal(
	caller address,
	slug string,
	title string,
	summary string,
	body string,
	tagsCSV string,
	priceUgnot int64,
	maxSupply int64,
	coAuthorStr string,
	coAuthorBps int64,
	citedPostIDsCSV string,
	citationBps int64,
) uint64 {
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
	if citationBps < 0 || citationBps > MaxCitationBps {
		panic("citationBps must be between 0 and 2000")
	}

	var coAuthor address
	coAuthorStr = strings.TrimSpace(coAuthorStr)
	if coAuthorStr != "" {
		coAuthor = address(coAuthorStr)
		if !coAuthor.IsValid() {
			panic("invalid co-author address")
		}
		if coAuthor == caller {
			panic("co-author cannot be the primary author")
		}
		if coAuthorBps <= 0 || coAuthorBps > MaxCoAuthorBps {
			panic("co-author bps must be between 1 and 5000")
		}
	} else {
		coAuthorBps = 0
	}

	id := nextPostID
	// Resolve citations: because only already-existing posts (ID < id) can be cited,
	// the citation graph is strictly a DAG (cycles are structurally impossible).
	candidateIDs := mdproof.MergeCitations(citedPostIDsCSV, body, id)
	var validCited []uint64
	for _, cid := range candidateIDs {
		citedPost, exists := postsByID[cid]
		if !exists {
			panic("cited post does not exist: #" + strconv.FormatUint(cid, 10))
		}
		if citedPost.AuthorAddr == caller {
			// Skip self-citations from royalty pool
			continue
		}
		validCited = append(validCited, cid)
	}
	if len(validCited) == 0 {
		citationBps = 0
	}

	nextPostID++
	nowHeight := runtime.ChainHeight()
	nowUnix := time.Now().Unix()
	contentHash := mdproof.HashArticle(handle, title, summary, body)
	chainHash := mdproof.HashRevisionChain("genesis", contentHash, 1)

	post := &Post{
		ID:             id,
		Slug:           slug,
		AuthorHandle:   handle,
		AuthorAddr:     caller,
		Title:          title,
		Summary:        summary,
		Body:           body,
		Tags:           parseTags(tagsCSV),
		WordCount:      mdproof.WordCount(body),
		ReadingMinutes: mdproof.ReadingMinutes(body),
		PriceUgnot:     priceUgnot,
		MaxSupply:      maxSupply,
		CoAuthor:       coAuthor,
		CoAuthorBps:    coAuthorBps,
		CitedPostIDs:   validCited,
		CitationBps:    citationBps,
		CreatedHeight:  nowHeight,
		CreatedUnix:    nowUnix,
		Version:        1,
		ContentHash:    contentHash,
		ChainHash:      chainHash,
		Revisions: []Revision{
			{
				Version:       1,
				ContentHash:   contentHash,
				ChainHash:     chainHash,
				UpdatedHeight: nowHeight,
				UpdatedUnix:   nowUnix,
			},
		},
	}

	postsByID[id] = post
	postOrder = append(postOrder, id)
	postBySlug[slugKey] = id
	prof.PostIDs = append(prof.PostIDs, id)

	for _, cid := range validCited {
		postsByID[cid].CitedByPostIDs = append(postsByID[cid].CitedByPostIDs, id)
	}

	chain.Emit(
		"PostPublished",
		"postId", strconv.FormatUint(id, 10),
		"author", handle,
		"slug", slug,
		"priceUgnot", strconv.FormatInt(priceUgnot, 10),
		"citations", strconv.Itoa(len(validCited)),
		"contentHash", contentHash,
		"chainHash", chainHash,
	)
	return id
}

// UpdatePost publishes a new hash-chained SHA-256 revision of an existing article.
func UpdatePost(cur realm, postID uint64, title, summary, body string) int {
	caller := cur.Previous().Address()
	post, ok := postsByID[postID]
	if !ok {
		panic("post not found")
	}
	if post.AuthorAddr != caller {
		panic("only the author can update this post")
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

	post.Title = title
	post.Summary = summary
	post.Body = body
	post.WordCount = mdproof.WordCount(body)
	post.ReadingMinutes = mdproof.ReadingMinutes(body)
	post.Version++
	post.ContentHash = mdproof.HashArticle(post.AuthorHandle, title, summary, body)
	post.ChainHash = mdproof.HashRevisionChain(post.ChainHash, post.ContentHash, post.Version)
	post.Revisions = append(post.Revisions, Revision{
		Version:       post.Version,
		ContentHash:   post.ContentHash,
		ChainHash:     post.ChainHash,
		UpdatedHeight: runtime.ChainHeight(),
		UpdatedUnix:   time.Now().Unix(),
	})

	chain.Emit(
		"PostUpdated",
		"postId", strconv.FormatUint(postID, 10),
		"version", strconv.Itoa(post.Version),
		"contentHash", post.ContentHash,
		"chainHash", post.ChainHash,
	)
	return post.Version
}

// TipCreator sends a 100% direct, zero-custody GNOT tip to a creator's wallet
// and records a permanent message on their Supporter Wall.
func TipCreator(cur realm, handle, message string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required for tipping")
	}
	caller := cur.Previous().Address()
	handle = validateHandle(handle)
	prof, ok := profilesByHandle[handle]
	if !ok {
		panic("creator handle not found")
	}

	message = strings.TrimSpace(message)
	if len(message) > MaxTipMsgLen {
		panic("tip message exceeds 200 characters")
	}

	sent := unsafe.OriginSend()
	amount := sent.AmountOf(DefaultDenom)
	if amount <= 0 {
		panic("must attach positive ugnot to tip")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()
	if b.GetCoin(realmAddr, DefaultDenom) < amount {
		panic("insufficient ugnot received by realm")
	}
	b.SendCoins(realmAddr, prof.Owner, chain.NewCoins(chain.NewCoin(DefaultDenom, amount)))

	tipID := nextTipID
	nextTipID++
	tip := &Tip{
		ID:            tipID,
		CreatorHandle: handle,
		Sender:        caller,
		AmountUgnot:   amount,
		Message:       message,
		CreatedHeight: runtime.ChainHeight(),
		CreatedUnix:   time.Now().Unix(),
	}
	tipsByHandle[handle] = append(tipsByHandle[handle], tip)
	if supportersByHandle[handle] == nil {
		supportersByHandle[handle] = make(map[string]bool)
	}
	supportersByHandle[handle][caller.String()] = true

	prof.TotalTipsUgnot += amount
	prof.TipCount++
	totalVolumeUgnot += amount

	chain.Emit(
		"CreatorTipped",
		"tipId", strconv.FormatUint(tipID, 10),
		"creator", handle,
		"sender", caller.String(),
		"amountUgnot", strconv.FormatInt(amount, 10),
	)
	return tipID
}

// CollectPost mints a transferable GRC721 collectible Edition of an article.
// Atomically distributes payment via p/byline/v3/splits across:
//   - Primary Author
//   - Co-Author (up to 50%)
//   - Cited Source Authors (up to 20%, zero-dust conservation)
//   - Reader Referrer (5%)
// Any excess ugnot attached is refunded atomically to the collector.
func CollectPost(cur realm, postID uint64, referrerStr string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required for collecting")
	}
	caller := cur.Previous().Address()
	post, ok := postsByID[postID]
	if !ok {
		panic("post not found")
	}
	if post.MaxSupply > 0 && post.MintedCount >= post.MaxSupply {
		panic("edition is sold out")
	}

	prof := profilesByHandle[post.AuthorHandle]
	sent := unsafe.OriginSend()
	attached := sent.AmountOf(DefaultDenom)
	if attached < post.PriceUgnot {
		panic("insufficient ugnot attached for this edition")
	}

	var referrer address
	referrerStr = strings.TrimSpace(referrerStr)
	if referrerStr != "" {
		cand := address(referrerStr)
		if cand.IsValid() && cand != caller && cand != post.AuthorAddr {
			referrer = cand
		}
	}

	if post.PriceUgnot > 0 {
		var citationShares []splits.CitationShare
		for _, cid := range post.CitedPostIDs {
			if cp, exists := postsByID[cid]; exists {
				citationShares = append(citationShares, splits.CitationShare{
					PostID: cid,
					Author: cp.AuthorAddr,
				})
			}
		}

		recs, err := splits.BuildEditionSplits(
			post.AuthorAddr,
			post.CoAuthor,
			post.CoAuthorBps,
			caller,
			referrer,
			ReferrerFeeBps,
			citationShares,
			post.CitationBps,
		)
		if err != nil {
			panic("split configuration error: " + err.Error())
		}

		allocs, err := splits.Compute(post.PriceUgnot, recs)
		if err != nil {
			panic("split computation error: " + err.Error())
		}

		// Record per-citation earnings before coalescing transfers
		citIdx := 0
		for _, a := range allocs {
			if a.Role == "citation" && citIdx < len(citationShares) {
				cid := citationShares[citIdx].PostID
				citIdx++
				if cp, exists := postsByID[cid]; exists && a.Amount > 0 {
					cp.CitationEarnedUgnot += a.Amount
					if cProf, ok := profilesByHandle[cp.AuthorHandle]; ok {
						cProf.TotalCitationsUgnot += a.Amount
					}
				}
			}
		}

		realmAddr := cur.Address()
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		if b.GetCoin(realmAddr, DefaultDenom) < attached {
			panic("insufficient ugnot received by realm")
		}
		for _, a := range splits.Coalesce(allocs) {
			if a.Amount > 0 {
				b.SendCoins(realmAddr, a.Addr, chain.NewCoins(chain.NewCoin(DefaultDenom, a.Amount)))
			}
		}

		// Refund any excess ugnot back to buyer
		excess := attached - post.PriceUgnot
		if excess > 0 {
			b.SendCoins(realmAddr, caller, chain.NewCoins(chain.NewCoin(DefaultDenom, excess)))
		}

		post.TotalEarnedUgnot += post.PriceUgnot
		prof.TotalSalesUgnot += post.PriceUgnot
		totalVolumeUgnot += post.PriceUgnot
	} else if attached > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(DefaultDenom, attached)))
	}

	post.MintedCount++
	prof.EditionCount++

	tokenID := nextEditionID
	nextEditionID++
	ed := &Edition{
		TokenID:      tokenID,
		PostID:       post.ID,
		Serial:       post.MintedCount,
		Minter:       caller,
		Collector:    caller,
		PaidUgnot:    post.PriceUgnot,
		Referrer:     referrer,
		Version:      post.Version,
		ContentHash:  post.ContentHash,
		ChainHash:    post.ChainHash,
		MintedHeight: runtime.ChainHeight(),
		MintedUnix:   time.Now().Unix(),
	}
	editionsByID[tokenID] = ed
	editionsByOwner[caller.String()] = append(editionsByOwner[caller.String()], tokenID)
	post.EditionIDs = append(post.EditionIDs, tokenID)

	chain.Emit(
		"EditionCollected",
		"tokenId", strconv.FormatUint(tokenID, 10),
		"postId", strconv.FormatUint(post.ID, 10),
		"serial", strconv.FormatInt(ed.Serial, 10),
		"collector", caller.String(),
		"paidUgnot", strconv.FormatInt(post.PriceUgnot, 10),
		"citationsPaid", strconv.Itoa(len(post.CitedPostIDs)),
	)
	return tokenID
}

// PostNote lets a verified GRC721 Edition holder (or the article's author) attach
// a permanent editorial note / marginalia to an article.
func PostNote(cur realm, postID uint64, body string) uint64 {
	caller := cur.Previous().Address()
	post, ok := postsByID[postID]
	if !ok {
		panic("post not found")
	}
	if caller != post.AuthorAddr && !HasCollected(caller, postID) {
		panic("must hold an edition of this post to leave a collector note")
	}
	body = strings.TrimSpace(body)
	if len(body) == 0 || len(body) > MaxNoteLen {
		panic("note must be 1 to 400 characters")
	}

	id := nextNoteID
	nextNoteID++
	note := &Note{
		ID:            id,
		PostID:        postID,
		Author:        caller,
		AuthorHandle:  handleByOwner[caller.String()],
		Body:          body,
		CreatedHeight: runtime.ChainHeight(),
		CreatedUnix:   time.Now().Unix(),
	}
	notesByPost[postID] = append(notesByPost[postID], note)

	chain.Emit(
		"NotePosted",
		"noteId", strconv.FormatUint(id, 10),
		"postId", strconv.FormatUint(postID, 10),
		"author", caller.String(),
	)
	return id
}

// --- Cross-Realm Public Read Helpers ---

func ResolveHandle(handle string) address {
	h, ok := mdproof.ValidateHandle(handle)
	if !ok {
		return ""
	}
	if p, exists := profilesByHandle[h]; exists {
		return p.Owner
	}
	return ""
}

func ResolveAddress(addr address) string {
	return handleByOwner[addr.String()]
}

func HasCollected(addr address, postID uint64) bool {
	for _, tid := range editionsByOwner[addr.String()] {
		if ed, ok := editionsByID[tid]; ok && ed.PostID == postID {
			return true
		}
	}
	return false
}

func IsSupporter(addr address, handle string) bool {
	h, ok := mdproof.ValidateHandle(handle)
	if !ok {
		return false
	}
	if sup, exists := supportersByHandle[h]; exists {
		return sup[addr.String()]
	}
	return false
}

func PostExists(postID uint64) bool {
	_, ok := postsByID[postID]
	return ok
}

func GetPostAuthor(postID uint64) address {
	if p, ok := postsByID[postID]; ok {
		return p.AuthorAddr
	}
	return ""
}

func GetPostTitle(postID uint64) string {
	if p, ok := postsByID[postID]; ok {
		return p.Title
	}
	return ""
}

func GetPostAuthorHandle(postID uint64) string {
	if p, ok := postsByID[postID]; ok {
		return p.AuthorHandle
	}
	return ""
}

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
		ContentHash:   ed.ContentHash,
	})
}

func GetCitationGraphSVG(postID uint64) string {
	post, ok := postsByID[postID]
	if !ok {
		return ""
	}
	var nodes []svgcard.CitationNode
	n := int64(len(post.CitedPostIDs))
	if n > 0 {
		each := post.CitationBps / n
		rem := post.CitationBps % n
		for i, cid := range post.CitedPostIDs {
			cp, exists := postsByID[cid]
			if !exists {
				continue
			}
			share := each
			if i == 0 {
				share += rem
			}
			nodes = append(nodes, svgcard.CitationNode{
				PostID:       cp.ID,
				Title:        cp.Title,
				AuthorHandle: cp.AuthorHandle,
				ShareBps:     share,
			})
		}
	}
	return svgcard.RenderCitationGraphSVG(post.ID, post.Title, post.AuthorHandle, nodes)
}
