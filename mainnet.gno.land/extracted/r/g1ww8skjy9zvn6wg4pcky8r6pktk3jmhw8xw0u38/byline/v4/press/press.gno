// Package press implements a cross-realm Editorial Collective & Curated Publication
// protocol on Gno.land. Registered Byline creators launch Publications, curate verified
// articles from r/byline/v4/hub into numbered Issues, and collect Issues with atomic
// zero-dust revenue splits across the Editor and every featured Author via p/byline/v4/splits.
package press

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/avl"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/mdproof"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/splits"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/svgcard"
	"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub"
)

const (
	DefaultDenom    = "ugnot"
	MaxEditorCutBps = 5000 // Max 50% editor curation fee
	MaxIssuePosts   = 8
)

type Publication struct {
	Slug          string
	Title         string
	Description   string
	Editor        address
	EditorHandle  string
	EditorCutBps  int64
	IssueIDs      []uint64
	TotalEarned   int64
	CreatedHeight int64
}

type Issue struct {
	ID            uint64
	PubSlug       string
	Number        int
	Title         string
	PostIDs       []uint64
	PriceUgnot    int64
	CollectedCnt  int64
	TotalEarned   int64
	CreatedHeight int64
	CreatedUnix   int64
}

var (
	pubsTree            *avl.Tree // slug -> *Publication
	pubSeqTree          *avl.Tree // PadUint64(seq) -> slug
	issuesTree          *avl.Tree // PadUint64(id) -> *Issue
	issueCollectorsTree *avl.Tree // PadUint64(issueID) + ":" + addr -> bool
	nextPubSeq          uint64    = 1
	nextIssueID         uint64    = 1
)

func init() {
	resetPress()
}

func resetPress() {
	pubsTree = avl.NewTree()
	pubSeqTree = avl.NewTree()
	issuesTree = avl.NewTree()
	issueCollectorsTree = avl.NewTree()
	nextPubSeq = 1
	nextIssueID = 1
}

func getPub(slug string) (*Publication, bool) {
	v, ok := pubsTree.Get(slug)
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Publication), true
}

func getIssue(id uint64) (*Issue, bool) {
	v, ok := issuesTree.Get(avl.PadUint64(id))
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Issue), true
}

func issueCollectorKey(issueID uint64, addr address) string {
	return avl.PadUint64(issueID) + ":" + addr.String()
}

// CreatePublication registers a curated editorial collective led by a verified Byline creator.
func CreatePublication(cur realm, slug, title, description string, editorCutBps int64) {
	caller := cur.Previous().Address()
	handle := hub.ResolveAddress(caller)
	if handle == "" {
		panic("only registered Byline creators can launch a publication")
	}
	cleanSlug, ok := mdproof.ValidateSlug(slug)
	if !ok {
		panic("invalid publication slug")
	}
	if _, exists := getPub(cleanSlug); exists {
		panic("publication slug already exists")
	}
	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > 80 {
		panic("publication title must be 1 to 80 characters")
	}
	if editorCutBps < 0 || editorCutBps > MaxEditorCutBps {
		panic("editorCutBps must be between 0 and 5000")
	}

	pubsTree.Set(cleanSlug, &Publication{
		Slug:          cleanSlug,
		Title:         title,
		Description:   strings.TrimSpace(description),
		Editor:        caller,
		EditorHandle:  handle,
		EditorCutBps:  editorCutBps,
		CreatedHeight: runtime.ChainHeight(),
	})
	pubSeqTree.Set(avl.PadUint64(nextPubSeq), cleanSlug)
	nextPubSeq++

	chain.Emit(
		"PublicationCreated",
		"slug", cleanSlug,
		"editor", handle,
		"editorCutBps", strconv.FormatInt(editorCutBps, 10),
	)
}

// PublishIssue curates existing verified articles from r/byline/v4/hub into a collectible Issue.
func PublishIssue(cur realm, pubSlug, title, postIDsCSV string, priceUgnot int64) uint64 {
	caller := cur.Previous().Address()
	pub, ok := getPub(strings.ToLower(strings.TrimSpace(pubSlug)))
	if !ok {
		panic("publication not found")
	}
	if pub.Editor != caller {
		panic("only the publication editor can publish issues")
	}
	title = strings.TrimSpace(title)
	if len(title) == 0 || len(title) > 100 {
		panic("issue title must be 1 to 100 characters")
	}
	if priceUgnot < 0 {
		panic("price cannot be negative")
	}

	var postIDs []uint64
	seen := make(map[uint64]bool)
	for _, part := range strings.Split(postIDsCSV, ",") {
		p := strings.TrimSpace(part)
		if p == "" {
			continue
		}
		pid, err := strconv.ParseUint(p, 10, 64)
		if err != nil || !hub.PostExists(pid) {
			panic("invalid or non-existent hub post ID: " + p)
		}
		if seen[pid] {
			continue
		}
		seen[pid] = true
		postIDs = append(postIDs, pid)
		if len(postIDs) >= MaxIssuePosts {
			break
		}
	}
	if len(postIDs) == 0 {
		panic("issue must include at least one valid hub post ID")
	}

	id := nextIssueID
	nextIssueID++
	issue := &Issue{
		ID:            id,
		PubSlug:       pub.Slug,
		Number:        len(pub.IssueIDs) + 1,
		Title:         title,
		PostIDs:       postIDs,
		PriceUgnot:    priceUgnot,
		CreatedHeight: runtime.ChainHeight(),
		CreatedUnix:   time.Now().Unix(),
	}
	issuesTree.Set(avl.PadUint64(id), issue)
	pub.IssueIDs = append(pub.IssueIDs, id)

	chain.Emit(
		"IssuePublished",
		"issueId", strconv.FormatUint(id, 10),
		"pubSlug", pub.Slug,
		"postCount", strconv.Itoa(len(postIDs)),
		"priceUgnot", strconv.FormatInt(priceUgnot, 10),
	)
	return id
}

// CollectIssue lets a reader collect an entire curated Issue, atomically splitting
// payment across the Publication Editor and every featured Author with 0-dust conservation.
func CollectIssue(cur realm, issueID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	caller := cur.Previous().Address()
	issue, ok := getIssue(issueID)
	if !ok {
		panic("issue not found")
	}
	pub, _ := getPub(issue.PubSlug)

	sent := unsafe.OriginSend()
	attached := sent.AmountOf(DefaultDenom)
	if attached < issue.PriceUgnot {
		panic("insufficient ugnot attached for this issue")
	}

	if issue.PriceUgnot > 0 {
		authors := make([]address, 0, len(issue.PostIDs))
		for _, pid := range issue.PostIDs {
			a := hub.GetPostAuthor(pid)
			if a.IsValid() {
				authors = append(authors, a)
			}
		}
		recs, err := splits.BuildIssueSplits(pub.Editor, pub.EditorCutBps, authors)
		if err != nil {
			panic("issue split error: " + err.Error())
		}
		allocs, err := splits.Compute(issue.PriceUgnot, recs)
		if err != nil {
			panic("issue compute error: " + err.Error())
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
		excess := attached - issue.PriceUgnot
		if excess > 0 {
			b.SendCoins(realmAddr, caller, chain.NewCoins(chain.NewCoin(DefaultDenom, excess)))
		}
		issue.TotalEarned += issue.PriceUgnot
		pub.TotalEarned += issue.PriceUgnot
	} else if attached > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), caller, chain.NewCoins(chain.NewCoin(DefaultDenom, attached)))
	}

	issue.CollectedCnt++
	issueCollectorsTree.Set(issueCollectorKey(issueID, caller), true)

	chain.Emit(
		"IssueCollected",
		"issueId", strconv.FormatUint(issueID, 10),
		"pubSlug", pub.Slug,
		"collector", caller.String(),
		"paidUgnot", strconv.FormatInt(issue.PriceUgnot, 10),
	)
}

func HasCollectedIssue(addr address, issueID uint64) bool {
	return issueCollectorsTree.Has(issueCollectorKey(issueID, addr))
}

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
			if c >= 0x20 {
				b.WriteByte(c)
			}
		}
	}
	return b.String()
}

func GetPublicationsJSON() string {
	var b strings.Builder
	b.WriteByte('[')
	first := true
	pubSeqTree.ReverseIterate("", "", func(_ string, v any) bool {
		p, ok := getPub(v.(string))
		if !ok {
			return false
		}
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"slug":"` + escJSON(p.Slug) +
			`","title":"` + escJSON(p.Title) +
			`","description":"` + escJSON(p.Description) +
			`","editorHandle":"` + escJSON(p.EditorHandle) +
			`","editorCutBps":` + strconv.FormatInt(p.EditorCutBps, 10) +
			`,"issueCount":` + strconv.Itoa(len(p.IssueIDs)) +
			`,"totalEarnedUgnot":` + strconv.FormatInt(p.TotalEarned, 10) + `}`)
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func GetIssuesJSON() string {
	var b strings.Builder
	b.WriteByte('[')
	first := true
	issuesTree.ReverseIterate("", "", func(_ string, v any) bool {
		is := v.(*Issue)
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"id":` + strconv.FormatUint(is.ID, 10) +
			`,"pubSlug":"` + escJSON(is.PubSlug) +
			`","number":` + strconv.Itoa(is.Number) +
			`,"title":"` + escJSON(is.Title) +
			`","priceUgnot":` + strconv.FormatInt(is.PriceUgnot, 10) +
			`,"collectedCount":` + strconv.FormatInt(is.CollectedCnt, 10) +
			`,"postIds":[`)
		for j, pid := range is.PostIDs {
			if j > 0 {
				b.WriteByte(',')
			}
			b.WriteString(strconv.FormatUint(pid, 10))
		}
		b.WriteString(`]}`)
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Byline Press Collectives\n\n")
	b.WriteString("Cross-realm curated editorial magazines with atomic multi-author revenue splits.\n\n")
	if pubSeqTree.Size() == 0 {
		b.WriteString("_No publications launched yet._\n")
		return b.String()
	}
	pubSeqTree.ReverseIterate("", "", func(_ string, v any) bool {
		pub, ok := getPub(v.(string))
		if !ok {
			return false
		}
		b.WriteString("## " + pub.Title + " (`" + pub.Slug + "`)\n\n")
		b.WriteString("Editor: `@" + pub.EditorHandle + "` · Editor Cut: " + svgcard.FormatBpsPercent(pub.EditorCutBps) +
			" · Volume: " + svgcard.FormatGNOT(pub.TotalEarned) + "\n\n")
		if pub.Description != "" {
			b.WriteString(pub.Description + "\n\n")
		}
		for _, iid := range pub.IssueIDs {
			is, ok := getIssue(iid)
			if !ok {
				continue
			}
			b.WriteString("### Issue #" + strconv.Itoa(is.Number) + ": " + is.Title + " (" + svgcard.FormatGNOT(is.PriceUgnot) + ")\n\n")
			for _, pid := range is.PostIDs {
				b.WriteString("- Post #" + strconv.FormatUint(pid, 10) + ": **" + hub.GetPostTitle(pid) + "** by `@" + hub.GetPostAuthorHandle(pid) + "`\n")
			}
			b.WriteString("\n")
		}
		return false
	})
	return b.String()
}
