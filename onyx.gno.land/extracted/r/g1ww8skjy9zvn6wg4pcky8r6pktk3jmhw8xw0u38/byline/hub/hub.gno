package hub

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/svgcard"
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
	tokenApprovals = make(map[uint64]address)
	operatorApprovals = make(map[string]map[string]bool)
	tipsByHandle = make(map[string][]*Tip)
	supportersByHandle = make(map[string]map[string]bool)
	nextPostID = 1
	nextEditionID = 1
	nextTipID = 1
	totalVolumeUgnot = 0
}

func computeContentHash(title, summary, body string) string {
	sum := sha256.Sum256([]byte(title + "\n" + summary + "\n" + body))
	return hex.EncodeToString(sum[:])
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

// PublishPost publishes an on-chain Markdown article under the caller's profile
// with configurable collectible edition price, supply cap, co-author split, and SHA-256 provenance.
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
	height := runtime.ChainHeight()
	now := time.Now().Unix()
	hash := computeContentHash(title, summary, body)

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
		CreatedHeight: height,
		CreatedUnix:   now,
		Version:       1,
		ContentHash:   hash,
		Revisions: []Revision{
			{
				Version:       1,
				ContentHash:   hash,
				UpdatedHeight: height,
				UpdatedUnix:   now,
			},
		},
	}

	postsByID[id] = post
	postOrder = append(postOrder, id)
	postBySlug[slugKey] = id
	prof.PostIDs = append(prof.PostIDs, id)

	chain.Emit(
		"PostPublished",
		"postId", strconv.FormatUint(id, 10),
		"author", handle,
		"slug", slug,
		"priceUgnot", strconv.FormatInt(priceUgnot, 10),
		"contentHash", hash,
	)
	return id
}

// UpdatePost publishes a new immutable SHA-256 revision of an existing article.
// Only the original author may update; previously minted editions preserve their original hash.
func UpdatePost(cur realm, postID uint64, title, summary, body, tagsCSV string) int {
	caller := cur.Previous().Address()
	post, ok := postsByID[postID]
	if !ok {
		panic("post not found")
	}
	if post.AuthorAddr != caller {
		panic("only the article author can publish a revision")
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

	hash := computeContentHash(title, summary, body)
	post.Title = title
	post.Summary = summary
	post.Body = body
	post.Tags = parseTags(tagsCSV)
	post.Version++
	post.ContentHash = hash
	post.Revisions = append(post.Revisions, Revision{
		Version:       post.Version,
		ContentHash:   hash,
		UpdatedHeight: runtime.ChainHeight(),
		UpdatedUnix:   time.Now().Unix(),
	})

	chain.Emit(
		"PostUpdated",
		"postId", strconv.FormatUint(postID, 10),
		"version", strconv.Itoa(post.Version),
		"contentHash", hash,
	)
	return post.Version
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
	if supportersByHandle[handle] == nil {
		supportersByHandle[handle] = make(map[string]bool)
	}
	supportersByHandle[handle][caller.String()] = true

	prof.TotalTipsUgnot += amt
	prof.TipCount++
	totalVolumeUgnot += amt

	chain.Emit(
		"CreatorTipped",
		"tipId", strconv.FormatUint(tipID, 10),
		"creator", handle,
		"sender", caller.String(),
		"amountUgnot", strconv.FormatInt(amt, 10),
	)
	return tipID
}

// CollectPost mints a transferable GRC721 collectible edition for an article.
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
		if referrer != "" {
			refAmt := (paid * ReferrerFeeBps) / BpsDenominator
			if refAmt > 0 {
				b.SendCoins(realmAddr, referrer, chain.NewCoins(chain.NewCoin(DefaultDenom, refAmt)))
				remaining -= refAmt
			}
		}
		if post.CoAuthor != "" && post.CoAuthorBps > 0 {
			coAmt := (remaining * post.CoAuthorBps) / BpsDenominator
			if coAmt > 0 {
				b.SendCoins(realmAddr, post.CoAuthor, chain.NewCoins(chain.NewCoin(DefaultDenom, coAmt)))
				remaining -= coAmt
			}
		}
		if remaining > 0 {
			b.SendCoins(realmAddr, post.AuthorAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, remaining)))
		}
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
		Minter:       caller,
		Collector:    caller,
		PaidUgnot:    paid,
		Referrer:     referrer,
		Version:      post.Version,
		ContentHash:  post.ContentHash,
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

	chain.Emit(
		"EditionCollected",
		"tokenId", strconv.FormatUint(tokenID, 10),
		"postId", strconv.FormatUint(postID, 10),
		"serial", strconv.FormatInt(ed.Serial, 10),
		"collector", caller.String(),
		"paidUgnot", strconv.FormatInt(paid, 10),
		"version", strconv.Itoa(ed.Version),
		"contentHash", ed.ContentHash,
	)
	return tokenID
}

// --- Composable Cross-Realm Gate & Identity API ---

// ResolveHandle resolves a Byline handle to an address in one call.
func ResolveHandle(handle string) address {
	p, ok := profilesByHandle[strings.TrimSpace(strings.ToLower(handle))]
	if !ok {
		return ""
	}
	return p.Owner
}

// ResolveAddress resolves a wallet address to its Byline handle.
func ResolveAddress(addr address) string {
	return handleByOwner[addr.String()]
}

// HasCollected returns true if addr currently owns at least one GRC721 edition of postID.
// Other realms can import Byline and gate features or perks in one call.
func HasCollected(addr address, postID uint64) bool {
	ids := editionsByOwner[addr.String()]
	for _, tokID := range ids {
		if ed, ok := editionsByID[tokID]; ok && ed.PostID == postID && ed.Collector == addr {
			return true
		}
	}
	return false
}

// IsSupporter returns true if addr has tipped the given creator handle.
func IsSupporter(addr address, handle string) bool {
	handle = strings.TrimSpace(strings.ToLower(handle))
	m, ok := supportersByHandle[handle]
	if !ok {
		return false
	}
	return m[addr.String()]
}

// GetPostCount returns total published articles.
func GetPostCount() int {
	return len(postOrder)
}

// GetEditionCount returns total minted GRC721 editions.
func GetEditionCount() int {
	return len(editionsByID)
}

// VerifyEditionJSON returns cryptographic provenance comparing a minted edition's
// recorded SHA-256 hash against the article's revision history.
func VerifyEditionJSON(tokenID uint64) string {
	ed, ok := editionsByID[tokenID]
	if !ok {
		return `{"valid":false,"error":"edition not found"}`
	}
	post, ok := postsByID[ed.PostID]
	if !ok {
		return `{"valid":false,"error":"post not found"}`
	}
	matched := false
	for _, rev := range post.Revisions {
		if rev.Version == ed.Version && rev.ContentHash == ed.ContentHash {
			matched = true
			break
		}
	}
	var b strings.Builder
	b.WriteString(`{"valid":`)
	b.WriteString(strconv.FormatBool(matched))
	b.WriteString(`,"tokenId":`)
	b.WriteString(strconv.FormatUint(ed.TokenID, 10))
	b.WriteString(`,"postId":`)
	b.WriteString(strconv.FormatUint(ed.PostID, 10))
	b.WriteString(`,"mintedVersion":`)
	b.WriteString(strconv.Itoa(ed.Version))
	b.WriteString(`,"currentVersion":`)
	b.WriteString(strconv.Itoa(post.Version))
	b.WriteString(`,"mintedHash":`)
	b.WriteString(jsonStr(ed.ContentHash))
	b.WriteString(`,"currentHash":`)
	b.WriteString(jsonStr(post.ContentHash))
	b.WriteString(`,"owner":`)
	b.WriteString(jsonStr(ed.Collector.String()))
	b.WriteByte('}')
	return b.String()
}

// --- JSON Query API ---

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

// GetEditionSVG returns the deterministic on-chain Swiss Print SVG card for a minted edition.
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

// GetCollectorEditionsJSON returns all GRC721 editions currently owned by a wallet address.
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


