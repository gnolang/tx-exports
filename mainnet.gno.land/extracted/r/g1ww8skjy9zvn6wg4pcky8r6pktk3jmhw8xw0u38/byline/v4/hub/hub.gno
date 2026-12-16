package hub

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/mdproof"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/splits"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/svgcard"
)

func init() {
	resetState()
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

	if _, exists := getProfile(handle); exists {
		panic("handle is already taken")
	}
	if _, exists := getHandleByOwner(caller.String()); exists {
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
	setProfile(handle, p)
	addCreatorSeq(handle)
	setHandleByOwner(caller.String(), handle)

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
	handle, ok := getHandleByOwner(caller.String())
	if !ok {
		panic("profile not found for caller")
	}
	p, _ := getProfile(handle)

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
		priceUgnot, maxSupply, 0, 0, coAuthorStr, coAuthorBps,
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
		priceUgnot, maxSupply, 0, 0, coAuthorStr, coAuthorBps,
		citedPostIDsCSV, citationBps,
	)
}

// PublishPostWithOptions publishes an article with explicit per-wallet collect limits
// and an optional timed collect window (Unix timestamp, 0 = open forever).
func PublishPostWithOptions(
	cur realm,
	slug string,
	title string,
	summary string,
	body string,
	tagsCSV string,
	priceUgnot int64,
	maxSupply int64,
	maxPerWallet int64,
	collectUntilUnix int64,
	coAuthorStr string,
	coAuthorBps int64,
	citedPostIDsCSV string,
	citationBps int64,
) uint64 {
	return publishPostInternal(
		cur.Previous().Address(),
		slug, title, summary, body, tagsCSV,
		priceUgnot, maxSupply, maxPerWallet, collectUntilUnix, coAuthorStr, coAuthorBps,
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
	maxPerWallet int64,
	collectUntilUnix int64,
	coAuthorStr string,
	coAuthorBps int64,
	citedPostIDsCSV string,
	citationBps int64,
) uint64 {
	handle, ok := getHandleByOwner(caller.String())
	if !ok {
		panic("register a Byline profile before publishing")
	}
	prof, _ := getProfile(handle)

	slug = validateSlug(slug)
	slugKey := handle + "/" + slug
	if hasPostSlug(slugKey) {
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
	if maxPerWallet < 0 {
		panic("max per wallet cannot be negative")
	}
	if collectUntilUnix < 0 {
		panic("collectUntilUnix cannot be negative")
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
		citedPost, exists := getPost(cid)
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
		PriceUgnot:       priceUgnot,
		MaxSupply:        maxSupply,
		MaxPerWallet:     maxPerWallet,
		CollectUntilUnix: collectUntilUnix,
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
				Title:         title,
				Summary:       summary,
				ContentHash:   contentHash,
				ChainHash:     chainHash,
				UpdatedHeight: nowHeight,
				UpdatedUnix:   nowUnix,
			},
		},
	}

	setPost(post)
	setPostSlug(slugKey, id)
	prof.PostIDs = append(prof.PostIDs, id)

	for _, cid := range validCited {
		if cp, exists := getPost(cid); exists {
			cp.CitedByPostIDs = append(cp.CitedByPostIDs, id)
			setPost(cp)
		}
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
	post, ok := getPost(postID)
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
		Title:         title,
		Summary:       summary,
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
	prof, ok := getProfile(handle)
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
	addTip(handle, tip)
	setSupporter(handle, caller.String())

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

// SetCollectLimits lets an article's author update its per-wallet limit or timed collect window.
func SetCollectLimits(cur realm, postID uint64, maxPerWallet, collectUntilUnix int64) {
	caller := cur.Previous().Address()
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if post.AuthorAddr != caller {
		panic("only the primary author can update collect limits")
	}
	if maxPerWallet < 0 {
		panic("max per wallet cannot be negative")
	}
	if collectUntilUnix < 0 {
		panic("collectUntilUnix cannot be negative")
	}
	post.MaxPerWallet = maxPerWallet
	post.CollectUntilUnix = collectUntilUnix
	chain.Emit(
		"CollectLimitsUpdated",
		"postId", strconv.FormatUint(postID, 10),
		"maxPerWallet", strconv.FormatInt(maxPerWallet, 10),
		"collectUntilUnix", strconv.FormatInt(collectUntilUnix, 10),
	)
}

// CloseCollecting lets an article's author permanently close minting early.
func CloseCollecting(cur realm, postID uint64) {
	caller := cur.Previous().Address()
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if post.AuthorAddr != caller {
		panic("only the primary author can close collecting")
	}
	post.CollectClosed = true
	chain.Emit("CollectingClosed", "postId", strconv.FormatUint(postID, 10))
}

// FollowCreator subscribes the caller to a creator's on-chain hub.
func FollowCreator(cur realm, handle string) {
	caller := cur.Previous().Address()
	h := validateHandle(handle)
	prof, ok := getProfile(h)
	if !ok {
		panic("creator handle not found")
	}
	if prof.Owner == caller {
		panic("cannot follow yourself")
	}
	if setFollow(caller.String(), h) {
		prof.FollowerCount++
		chain.Emit("CreatorFollowed", "handle", h, "follower", caller.String())
	}
}

// UnfollowCreator removes the caller's subscription to a creator's hub.
func UnfollowCreator(cur realm, handle string) {
	caller := cur.Previous().Address()
	h := validateHandle(handle)
	prof, ok := getProfile(h)
	if !ok {
		panic("creator handle not found")
	}
	if removeFollow(caller.String(), h) {
		if prof.FollowerCount > 0 {
			prof.FollowerCount--
		}
		chain.Emit("CreatorUnfollowed", "handle", h, "follower", caller.String())
	}
}

func IsFollowing(followerAddr, handle string) bool {
	h := strings.ToLower(strings.TrimSpace(handle))
	return isFollowingAddr(strings.TrimSpace(followerAddr), h)
}

func GetWalletMintedCount(postID uint64, walletAddr string) int64 {
	return getMintedByWallet(postID, strings.TrimSpace(walletAddr))
}

// CollectPost mints a transferable GRC721 collectible Edition of an article.
// Atomically distributes payment via p/byline/v4/splits across:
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
	return collectPostInternal(cur, caller, postID, caller, 1, referrerStr)
}

// CollectPostFor mints 1..MaxCollectBatch editions of an article directly to a recipient
// address or @handle (defaulting to the caller when recipientStr is empty) while enforcing
// per-wallet limits, timed collect windows, and atomic zero-dust payout splits.
func CollectPostFor(cur realm, postID uint64, recipientStr string, quantity int64, referrerStr string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required for collecting")
	}
	caller := cur.Previous().Address()
	recipient := caller
	recipientStr = strings.TrimSpace(recipientStr)
	if recipientStr != "" {
		if strings.HasPrefix(recipientStr, "@") {
			h := validateHandle(strings.TrimPrefix(recipientStr, "@"))
			p, ok := getProfile(h)
			if !ok {
				panic("recipient handle not found")
			}
			recipient = p.Owner
		} else {
			cand := address(recipientStr)
			if cand.IsValid() {
				recipient = cand
			} else {
				h, okH := mdproof.ValidateHandle(recipientStr)
				if !okH {
					panic("invalid recipient address or handle")
				}
				p, okP := getProfile(h)
				if !okP {
					panic("recipient handle not found")
				}
				recipient = p.Owner
			}
		}
	}
	return collectPostInternal(cur, caller, postID, recipient, quantity, referrerStr)
}

func collectPostInternal(cur realm, caller address, postID uint64, recipient address, quantity int64, referrerStr string) uint64 {
	if quantity <= 0 || quantity > MaxCollectBatch {
		panic("quantity must be between 1 and 10")
	}
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if post.CollectClosed {
		panic("collecting is closed for this edition")
	}
	if post.CollectUntilUnix > 0 && time.Now().Unix() > post.CollectUntilUnix {
		panic("collect window has ended")
	}
	if post.MaxSupply > 0 && post.MintedCount+quantity > post.MaxSupply {
		panic("edition is sold out")
	}
	if post.MaxPerWallet > 0 && getMintedByWallet(postID, caller.String())+quantity > post.MaxPerWallet {
		panic("per-wallet collect limit reached")
	}

	unitPrice := post.PriceUgnot
	if unitPrice > 0 && post.MemberFreeCollect && IsActiveMember(caller, post.AuthorHandle) {
		unitPrice = 0
	}

	var totalCost int64
	if unitPrice > 0 {
		if quantity > (1<<62)/unitPrice {
			panic("total cost overflow")
		}
		totalCost = unitPrice * quantity
	}

	prof, _ := getProfile(post.AuthorHandle)
	sent := unsafe.OriginSend()
	attached := sent.AmountOf(DefaultDenom)
	if attached < totalCost {
		panic("insufficient ugnot attached for this edition")
	}

	var referrer address
	referrerStr = strings.TrimSpace(referrerStr)
	if referrerStr != "" {
		cand := address(referrerStr)
		if cand.IsValid() && cand != caller && cand != recipient && cand != post.AuthorAddr {
			referrer = cand
		}
	}

	if totalCost > 0 {
		var hop1Shares []splits.CitationShare
		var hop2Shares []splits.CitationShare
		seenHop1 := make(map[uint64]bool)
		seenHop2 := make(map[uint64]bool)

		for _, cid := range post.CitedPostIDs {
			if cp, exists := getPost(cid); exists {
				seenHop1[cid] = true
				hop1Shares = append(hop1Shares, splits.CitationShare{
					PostID: cid,
					Author: cp.AuthorAddr,
				})
			}
		}
		for _, cid := range post.CitedPostIDs {
			cp, exists := getPost(cid)
			if !exists {
				continue
			}
			for _, cid2 := range cp.CitedPostIDs {
				if cid2 == post.ID || seenHop1[cid2] || seenHop2[cid2] || len(hop2Shares) >= 4 {
					continue
				}
				if cp2, ok2 := getPost(cid2); ok2 {
					seenHop2[cid2] = true
					hop2Shares = append(hop2Shares, splits.CitationShare{
						PostID: cid2,
						Author: cp2.AuthorAddr,
					})
				}
			}
		}

		recs, err := splits.BuildEditionSplits2Hop(
			post.AuthorAddr,
			post.CoAuthor,
			post.CoAuthorBps,
			caller,
			referrer,
			ReferrerFeeBps,
			hop1Shares,
			hop2Shares,
			post.CitationBps,
		)
		if err != nil {
			panic("split configuration error: " + err.Error())
		}

		allocs, err := splits.Compute(totalCost, recs)
		if err != nil {
			panic("split computation error: " + err.Error())
		}

		// Record per-citation earnings across both Hop-1 and Hop-2 before coalescing transfers
		hop1Idx := 0
		hop2Idx := 0
		for _, a := range allocs {
			if a.Role == "citation_hop1" && hop1Idx < len(hop1Shares) {
				cid := hop1Shares[hop1Idx].PostID
				hop1Idx++
				if cp, exists := getPost(cid); exists && a.Amount > 0 {
					cp.CitationEarnedUgnot += a.Amount
					if cProf, ok := getProfile(cp.AuthorHandle); ok {
						cProf.TotalCitationsUgnot += a.Amount
					}
				}
			} else if a.Role == "citation_hop2" && hop2Idx < len(hop2Shares) {
				cid := hop2Shares[hop2Idx].PostID
				hop2Idx++
				if cp, exists := getPost(cid); exists && a.Amount > 0 {
					cp.CitationEarnedUgnot += a.Amount
					if cProf, ok := getProfile(cp.AuthorHandle); ok {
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
		excess := attached - totalCost
		if excess > 0 {
			b.SendCoins(realmAddr, caller, chain.NewCoins(chain.NewCoin(DefaultDenom, excess)))
		}

		post.TotalEarnedUgnot += totalCost
		prof.TotalSalesUgnot += totalCost
		totalVolumeUgnot += totalCost
	} else if attached > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(DefaultDenom, attached)))
	}

	nowHeight := runtime.ChainHeight()
	nowUnix := time.Now().Unix()
	addMintedByWallet(postID, caller.String(), quantity)
	setSupporter(post.AuthorHandle, caller.String())
	setSupporter(post.AuthorHandle, recipient.String())

	var lastTokenID uint64
	for i := int64(0); i < quantity; i++ {
		post.MintedCount++
		prof.EditionCount++

		tokenID := nextEditionID
		nextEditionID++
		ed := &Edition{
			TokenID:      tokenID,
			PostID:       post.ID,
			Serial:       post.MintedCount,
			Minter:       caller,
			Collector:    recipient,
			PaidUgnot:    unitPrice,
			Referrer:     referrer,
			Version:      post.Version,
			ContentHash:  post.ContentHash,
			ChainHash:    post.ChainHash,
			MintedHeight: nowHeight,
			MintedUnix:   nowUnix,
		}
		setEdition(ed)
		addOwnedToken(recipient.String(), tokenID, post.ID)
		post.EditionIDs = append(post.EditionIDs, tokenID)
		lastTokenID = tokenID

		chain.Emit(
			"EditionCollected",
			"tokenId", strconv.FormatUint(tokenID, 10),
			"postId", strconv.FormatUint(post.ID, 10),
			"serial", strconv.FormatInt(ed.Serial, 10),
			"collector", recipient.String(),
			"minter", caller.String(),
			"paidUgnot", strconv.FormatInt(unitPrice, 10),
			"citationsPaid", strconv.Itoa(len(post.CitedPostIDs)),
		)
	}
	return lastTokenID
}

// PostNote lets a verified GRC721 Edition holder (or the article's author) attach
// a permanent editorial note / marginalia to an article.
func PostNote(cur realm, postID uint64, body string) uint64 {
	caller := cur.Previous().Address()
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if caller != post.AuthorAddr && !HasCollected(caller, postID) && !IsActiveMember(caller, post.AuthorHandle) {
		panic("must hold an edition or active membership to leave a collector note")
	}
	body = strings.TrimSpace(body)
	if len(body) == 0 || len(body) > MaxNoteLen {
		panic("note must be 1 to 400 characters")
	}

	id := nextNoteID
	nextNoteID++
	noteAuthorHandle, _ := getHandleByOwner(caller.String())
	note := &Note{
		ID:            id,
		PostID:        postID,
		Author:        caller,
		AuthorHandle:  noteAuthorHandle,
		Body:          body,
		CreatedHeight: runtime.ChainHeight(),
		CreatedUnix:   time.Now().Unix(),
	}
	addNote(postID, note)

	chain.Emit(
		"NotePosted",
		"noteId", strconv.FormatUint(id, 10),
		"postId", strconv.FormatUint(postID, 10),
		"author", caller.String(),
	)
	return id
}

// ReplyNote lets an edition holder or article author post a threaded reply to an existing note.
func ReplyNote(cur realm, postID, parentNoteID uint64, body string) uint64 {
	caller := cur.Previous().Address()
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if caller != post.AuthorAddr && !HasCollected(caller, postID) && !IsActiveMember(caller, post.AuthorHandle) {
		panic("must hold an edition or active membership to reply to a collector note")
	}
	if parentNoteID == 0 {
		panic("parentNoteId is required")
	}
	if _, exists := getNote(postID, parentNoteID); !exists {
		panic("parent note not found on this post")
	}
	body = strings.TrimSpace(body)
	if len(body) == 0 || len(body) > MaxNoteLen {
		panic("note must be 1 to 400 characters")
	}

	id := nextNoteID
	nextNoteID++
	noteAuthorHandle, _ := getHandleByOwner(caller.String())
	note := &Note{
		ID:            id,
		PostID:        postID,
		ParentNoteID:  parentNoteID,
		Author:        caller,
		AuthorHandle:  noteAuthorHandle,
		Body:          body,
		CreatedHeight: runtime.ChainHeight(),
		CreatedUnix:   time.Now().Unix(),
	}
	addNote(postID, note)

	chain.Emit(
		"NoteReplied",
		"noteId", strconv.FormatUint(id, 10),
		"parentNoteId", strconv.FormatUint(parentNoteID, 10),
		"postId", strconv.FormatUint(postID, 10),
		"author", caller.String(),
	)
	return id
}

// PinNote lets the article author pin (or unpin with noteID=0) a collector note to the top.
func PinNote(cur realm, postID, noteID uint64) {
	caller := cur.Previous().Address()
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if caller != post.AuthorAddr {
		panic("only the author can pin a note")
	}
	if noteID != 0 {
		if _, exists := getNote(postID, noteID); !exists {
			panic("note not found on this post")
		}
	}
	post.PinnedNoteID = noteID
	chain.Emit(
		"NotePinned",
		"postId", strconv.FormatUint(postID, 10),
		"noteId", strconv.FormatUint(noteID, 10),
	)
}

// SetPostCover sets or clears a verified HTTPS cover image URL for an article.
func SetPostCover(cur realm, postID uint64, coverURL string) {
	caller := cur.Previous().Address()
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if caller != post.AuthorAddr {
		panic("only the author can update the cover image")
	}
	trimmed := strings.TrimSpace(coverURL)
	if trimmed == "" {
		post.CoverURL = ""
	} else {
		clean, valid := mdproof.SanitizeURL(trimmed)
		if !valid || !strings.HasPrefix(clean, "https://") {
			panic("cover URL must be a valid https:// URL")
		}
		post.CoverURL = clean
	}
	chain.Emit(
		"PostCoverUpdated",
		"postId", strconv.FormatUint(postID, 10),
		"coverUrl", post.CoverURL,
	)
}

// CreateSeries creates an ordered multi-part editorial series owned by the caller's Creator Hub.
func CreateSeries(cur realm, slug, title, description string) uint64 {
	caller := cur.Previous().Address()
	handle, ok := getHandleByOwner(caller.String())
	if !ok {
		panic("register a creator profile before creating a series")
	}
	cleanSlug, valid := mdproof.ValidateSlug(slug)
	if !valid {
		panic("invalid series slug")
	}
	if _, exists := getSeries(cleanSlug); exists {
		panic("series slug already taken")
	}
	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > 120 {
		panic("series title must be 1 to 120 characters")
	}
	description = strings.TrimSpace(description)
	if len(description) > 280 {
		panic("series description exceeds 280 chars")
	}

	id := nextSeriesID
	nextSeriesID++
	s := &Series{
		ID:           id,
		Slug:         cleanSlug,
		Title:        title,
		Description:  description,
		AuthorAddr:   caller,
		AuthorHandle: handle,
		PostIDs:      nil,
		CreatedUnix:  time.Now().Unix(),
	}
	setSeries(s)
	addSeriesSeq(id, cleanSlug)

	chain.Emit(
		"SeriesCreated",
		"seriesId", strconv.FormatUint(id, 10),
		"slug", cleanSlug,
		"author", handle,
	)
	return id
}

// AddPostToSeries appends one of the caller's essays into an existing Series.
func AddPostToSeries(cur realm, slug string, postID uint64) {
	caller := cur.Previous().Address()
	cleanSlug, valid := mdproof.ValidateSlug(slug)
	if !valid {
		panic("invalid series slug")
	}
	s, ok := getSeries(cleanSlug)
	if !ok {
		panic("series not found")
	}
	if s.AuthorAddr != caller {
		panic("only the series owner can add posts")
	}
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if post.AuthorAddr != caller {
		panic("only the post author can assign it to a series")
	}
	if post.SeriesSlug != "" && post.SeriesSlug != cleanSlug {
		if oldSeries, exists := getSeries(post.SeriesSlug); exists {
			var kept []uint64
			for _, id := range oldSeries.PostIDs {
				if id != postID {
					kept = append(kept, id)
				}
			}
			oldSeries.PostIDs = kept
		}
	}
	for _, existing := range s.PostIDs {
		if existing == postID {
			post.SeriesSlug = cleanSlug
			return
		}
	}
	s.PostIDs = append(s.PostIDs, postID)
	post.SeriesSlug = cleanSlug

	chain.Emit(
		"PostAddedToSeries",
		"slug", cleanSlug,
		"postId", strconv.FormatUint(postID, 10),
	)
}

// --- Cross-Realm Public Read Helpers ---

func ResolveHandle(handle string) address {
	h, ok := mdproof.ValidateHandle(handle)
	if !ok {
		return ""
	}
	if p, exists := getProfile(h); exists {
		return p.Owner
	}
	return ""
}

func ResolveAddress(addr address) string {
	h, _ := getHandleByOwner(addr.String())
	return h
}

func HasCollected(addr address, postID uint64) bool {
	return hasOwnerPost(addr.String(), postID)
}

func IsSupporter(addr address, handle string) bool {
	h, ok := mdproof.ValidateHandle(handle)
	if !ok {
		return false
	}
	return isSupporterAddr(h, addr.String())
}

func PostExists(postID uint64) bool {
	_, ok := getPost(postID)
	return ok
}

func GetPostAuthor(postID uint64) address {
	if p, ok := getPost(postID); ok {
		return p.AuthorAddr
	}
	return ""
}

func GetPostTitle(postID uint64) string {
	if p, ok := getPost(postID); ok {
		return p.Title
	}
	return ""
}

func GetPostAuthorHandle(postID uint64) string {
	if p, ok := getPost(postID); ok {
		return p.AuthorHandle
	}
	return ""
}

func GetEditionSVG(tokenID uint64) string {
	ed, ok := getEdition(tokenID)
	if !ok {
		return ""
	}
	post, ok := getPost(ed.PostID)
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
	post, ok := getPost(postID)
	if !ok {
		return ""
	}
	var nodes []svgcard.CitationNode
	n := int64(len(post.CitedPostIDs))
	if n > 0 {
		each := post.CitationBps / n
		rem := post.CitationBps % n
		for i, cid := range post.CitedPostIDs {
			cp, exists := getPost(cid)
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

func GetEditionPostID(tokenID uint64) uint64 {
	if ed, ok := getEdition(tokenID); ok {
		return ed.PostID
	}
	return 0
}

func GetEditionSerial(tokenID uint64) int64 {
	if ed, ok := getEdition(tokenID); ok {
		return ed.Serial
	}
	return 0
}

// GetPostSplitInfo returns the author, optional co-author, citation BPS, and deduped
// Hop-1 + Hop-2 CitationShare slices for cross-realm secondary market & bounty payouts.
func GetPostSplitInfo(postID uint64) (address, address, int64, int64, []splits.CitationShare, []splits.CitationShare) {
	post, ok := getPost(postID)
	if !ok {
		return "", "", 0, 0, nil, nil
	}
	var hop1 []splits.CitationShare
	var hop2 []splits.CitationShare
	seen1 := make(map[uint64]bool)
	seen2 := make(map[uint64]bool)

	for _, cid := range post.CitedPostIDs {
		if cp, exists := getPost(cid); exists {
			seen1[cid] = true
			hop1 = append(hop1, splits.CitationShare{PostID: cid, Author: cp.AuthorAddr})
		}
	}
	for _, cid := range post.CitedPostIDs {
		cp, exists := getPost(cid)
		if !exists {
			continue
		}
		for _, cid2 := range cp.CitedPostIDs {
			if cid2 == post.ID || seen1[cid2] || seen2[cid2] || len(hop2) >= 4 {
				continue
			}
			if cp2, ok2 := getPost(cid2); ok2 {
				seen2[cid2] = true
				hop2 = append(hop2, splits.CitationShare{PostID: cid2, Author: cp2.AuthorAddr})
			}
		}
	}
	return post.AuthorAddr, post.CoAuthor, post.CoAuthorBps, post.CitationBps, hop1, hop2
}

// GetProtocolGraphSVG renders the protocol-wide Citation Royalty DAG SVG for up to 16 posts.
func GetProtocolGraphSVG() string {
	var nodes []svgcard.GraphArticleNode
	postsTree.Iterate("", "", func(_ string, v any) bool {
		if len(nodes) >= 16 {
			return true
		}
		p := v.(*Post)
		nodes = append(nodes, svgcard.GraphArticleNode{
			PostID:              p.ID,
			Title:               p.Title,
			AuthorHandle:        p.AuthorHandle,
			CitedPostIDs:        p.CitedPostIDs,
			CitationEarnedUgnot: p.CitationEarnedUgnot,
		})
		return false
	})
	return svgcard.RenderProtocolGraphSVG(nodes)
}


// IsActiveMember returns true if addr holds a non-expired membership for handle.
func IsActiveMember(addr address, handle string) bool {
	clean := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(handle, "@")))
	m, ok := getMembership(clean, addr.String())
	return ok && m.ExpiresUnix > time.Now().Unix()
}

// PostNoteWithQuote attaches an edition- or member-gated note anchored to a highlighted quote.
func PostNoteWithQuote(cur realm, postID uint64, quote, body string) uint64 {
	caller := cur.Previous().Address()
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if caller != post.AuthorAddr && !HasCollected(caller, postID) && !IsActiveMember(caller, post.AuthorHandle) {
		panic("must hold an edition or active membership to leave a collector note")
	}
	quote = strings.TrimSpace(quote)
	if len(quote) > 280 {
		panic("quote must be at most 280 characters")
	}
	body = strings.TrimSpace(body)
	if len(body) == 0 || len(body) > MaxNoteLen {
		panic("note must be 1 to 400 characters")
	}

	id := nextNoteID
	nextNoteID++
	noteAuthorHandle, _ := getHandleByOwner(caller.String())
	note := &Note{
		ID:            id,
		PostID:        postID,
		Author:        caller,
		AuthorHandle:  noteAuthorHandle,
		Quote:         quote,
		Body:          body,
		CreatedHeight: runtime.ChainHeight(),
		CreatedUnix:   time.Now().Unix(),
	}
	addNote(postID, note)

	chain.Emit(
		"NotePosted",
		"noteId", strconv.FormatUint(id, 10),
		"postId", strconv.FormatUint(postID, 10),
		"author", caller.String(),
	)
	return id
}

// PinPost pins (or unpins with postID=0) a featured essay at the top of the author's Creator Hub.
func PinPost(cur realm, postID uint64) {
	caller := cur.Previous().Address()
	handle, ok := getHandleByOwner(caller.String())
	if !ok {
		panic("creator profile required")
	}
	prof, _ := getProfile(handle)
	if postID != 0 {
		post, exists := getPost(postID)
		if !exists || post.AuthorAddr != caller {
			panic("post not found or not owned by caller")
		}
	}
	prof.PinnedPostID = postID
	chain.Emit("PostPinned", "handle", handle, "postId", strconv.FormatUint(postID, 10))
}

// ConfigureMembership sets or disables (priceUgnot=0) the creator's timed Season Pass tier.
func ConfigureMembership(cur realm, title string, priceUgnot, durationDays int64) {
	caller := cur.Previous().Address()
	handle, ok := getHandleByOwner(caller.String())
	if !ok {
		panic("creator profile required")
	}
	prof, _ := getProfile(handle)
	if priceUgnot == 0 {
		prof.MembershipTitle = ""
		prof.MembershipPriceUgnot = 0
		prof.MembershipDurationDays = 0
		chain.Emit("MembershipConfigured", "handle", handle, "priceUgnot", "0")
		return
	}
	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > 80 {
		panic("membership title must be 1 to 80 characters")
	}
	if priceUgnot < 0 || durationDays <= 0 || durationDays > 3650 {
		panic("invalid membership price or duration")
	}
	prof.MembershipTitle = title
	prof.MembershipPriceUgnot = priceUgnot
	prof.MembershipDurationDays = durationDays
	chain.Emit("MembershipConfigured", "handle", handle, "priceUgnot", strconv.FormatInt(priceUgnot, 10))
}

// SubscribeCreator purchases or extends a creator's active Membership Pass with 0% realm custody.
func SubscribeCreator(cur realm, handle string) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	clean := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(handle, "@")))
	prof, ok := getProfile(clean)
	if !ok {
		panic("creator profile not found")
	}
	if prof.MembershipPriceUgnot <= 0 || prof.MembershipDurationDays <= 0 {
		panic("creator does not have an active membership tier")
	}
	caller := cur.Previous().Address()
	if caller == prof.Owner {
		panic("cannot subscribe to own creator hub")
	}

	sent := unsafe.OriginSend()
	attached := sent.AmountOf(DefaultDenom)
	if attached < prof.MembershipPriceUgnot {
		panic("insufficient ugnot attached for membership")
	}

	realmAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(realmAddr, DefaultDenom) < attached {
		panic("insufficient ugnot received by realm")
	}
	b.SendCoins(realmAddr, prof.Owner, chain.NewCoins(chain.NewCoin(DefaultDenom, prof.MembershipPriceUgnot)))
	excess := attached - prof.MembershipPriceUgnot
	if excess > 0 {
		b.SendCoins(realmAddr, caller, chain.NewCoins(chain.NewCoin(DefaultDenom, excess)))
	}

	now := time.Now().Unix()
	periodSec := prof.MembershipDurationDays * 86400
	existing, hadPrev := getMembership(clean, caller.String())
	startFrom := now
	if hadPrev && existing.ExpiresUnix > now {
		startFrom = existing.ExpiresUnix
	}
	mHandle, _ := getHandleByOwner(caller.String())
	if !hadPrev {
		prof.MemberCount++
	}
	joined := now
	totalPaid := prof.MembershipPriceUgnot
	if hadPrev {
		joined = existing.JoinedUnix
		totalPaid += existing.PaidUgnot
	}
	setMembership(&Membership{
		Handle:       clean,
		Member:       caller,
		MemberHandle: mHandle,
		ExpiresUnix:  startFrom + periodSec,
		PaidUgnot:    totalPaid,
		JoinedUnix:   joined,
	})
	prof.TotalMembershipUgnot += prof.MembershipPriceUgnot
	totalVolumeUgnot += prof.MembershipPriceUgnot
	setSupporter(clean, caller.String())

	chain.Emit(
		"CreatorSubscribed",
		"handle", clean,
		"member", caller.String(),
		"paidUgnot", strconv.FormatInt(prof.MembershipPriceUgnot, 10),
	)
}

// SetMemberFreeCollect toggles whether active members of the author can collect the essay for 0 GNOT.
func SetMemberFreeCollect(cur realm, postID uint64, enabled bool) {
	caller := cur.Previous().Address()
	post, ok := getPost(postID)
	if !ok {
		panic("post not found")
	}
	if post.AuthorAddr != caller {
		panic("only the author can update member-free collect")
	}
	post.MemberFreeCollect = enabled
	chain.Emit(
		"MemberFreeCollectUpdated",
		"postId", strconv.FormatUint(postID, 10),
		"enabled", strconv.FormatBool(enabled),
	)
}
