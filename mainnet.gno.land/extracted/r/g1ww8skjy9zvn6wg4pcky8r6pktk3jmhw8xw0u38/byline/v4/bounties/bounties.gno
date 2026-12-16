// Package bounties implements on-chain escrowed Research Bounties & Editorial
// Commissions for Byline v4 using 100% AVL storage (p/byline/v4/avl). Sponsors escrow
// GNOT for research briefs, verified Byline authors submit hub articles, and AwardBounty
// atomically streams 100% of the bounty across the winning author, co-author, and 2-hop Citation DAG.
package bounties

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/avl"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/splits"
	"gno.land/p/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/svgcard"
	"gno.land/r/g1ww8skjy9zvn6wg4pcky8r6pktk3jmhw8xw0u38/byline/v4/hub"
)

const DefaultDenom = "ugnot"

type Bounty struct {
	ID                uint64
	Sponsor           address
	Title             string
	Brief             string
	TagsCSV           string
	RewardUgnot       int64
	Status            string // "open", "awarded", "cancelled"
	SubmissionPostIDs []uint64
	WinnerPostID      uint64
	WinnerAddr        address
	CreatedHeight     int64
}

var (
	bountiesTree       *avl.Tree // PadUint64(id) -> *Bounty
	submissionsTree    *avl.Tree // PadUint64(bountyID) + ":" + PadUint64(postID) -> bool
	nextBountyID       uint64    = 1
	totalEscrowedUgnot int64
	totalAwardedUgnot  int64
)

func init() {
	resetBounties()
}

func resetBounties() {
	bountiesTree = avl.NewTree()
	submissionsTree = avl.NewTree()
	nextBountyID = 1
	totalEscrowedUgnot = 0
	totalAwardedUgnot = 0
}

func getBounty(id uint64) (*Bounty, bool) {
	v, ok := bountiesTree.Get(avl.PadUint64(id))
	if !ok || v == nil {
		return nil, false
	}
	return v.(*Bounty), true
}

func subKey(bountyID, postID uint64) string {
	return avl.PadUint64(bountyID) + ":" + avl.PadUint64(postID)
}

// CreateBounty escrows attached GNOT into an on-chain research bounty.
func CreateBounty(cur realm, title, brief, tagsCSV string) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	title = strings.TrimSpace(title)
	brief = strings.TrimSpace(brief)
	if len(title) == 0 || len(title) > 100 {
		panic("bounty title must be 1 to 100 characters")
	}
	if len(brief) == 0 || len(brief) > 600 {
		panic("bounty brief must be 1 to 600 characters")
	}
	attached := unsafe.OriginSend().AmountOf(DefaultDenom)
	if attached <= 0 {
		panic("must attach positive ugnot reward")
	}
	caller := cur.Previous().Address()

	id := nextBountyID
	nextBountyID++
	bountiesTree.Set(avl.PadUint64(id), &Bounty{
		ID:            id,
		Sponsor:       caller,
		Title:         title,
		Brief:         brief,
		TagsCSV:       strings.TrimSpace(tagsCSV),
		RewardUgnot:   attached,
		Status:        "open",
		CreatedHeight: runtime.ChainHeight(),
	})
	totalEscrowedUgnot += attached

	chain.Emit(
		"BountyCreated",
		"bountyId", strconv.FormatUint(id, 10),
		"sponsor", caller.String(),
		"rewardUgnot", strconv.FormatInt(attached, 10),
	)
	return id
}

// SubmitArticle links a verified Byline hub article authored by caller to an open bounty.
func SubmitArticle(cur realm, bountyID, postID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	bounty, ok := getBounty(bountyID)
	if !ok || bounty.Status != "open" {
		panic("bounty is not open")
	}
	if !hub.PostExists(postID) {
		panic("target post does not exist")
	}
	caller := cur.Previous().Address()
	if hub.GetPostAuthor(postID) != caller {
		panic("only the article author can submit to a bounty")
	}
	key := subKey(bountyID, postID)
	if submissionsTree.Has(key) {
		panic("article already submitted to this bounty")
	}
	submissionsTree.Set(key, true)
	bounty.SubmissionPostIDs = append(bounty.SubmissionPostIDs, postID)

	chain.Emit(
		"BountySubmission",
		"bountyId", strconv.FormatUint(bountyID, 10),
		"postId", strconv.FormatUint(postID, 10),
		"author", caller.String(),
	)
}

// AwardBounty releases 100% of escrowed reward atomically across the winning author,
// optional co-author, and 2-hop Citation Royalty DAG.
func AwardBounty(cur realm, bountyID, postID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	bounty, ok := getBounty(bountyID)
	if !ok || bounty.Status != "open" {
		panic("bounty is not open")
	}
	caller := cur.Previous().Address()
	if caller != bounty.Sponsor {
		panic("only bounty sponsor can award")
	}
	if !submissionsTree.Has(subKey(bountyID, postID)) {
		panic("article was not submitted to this bounty")
	}

	author, coAuthor, coAuthorBps, citationBps, hop1, hop2 := hub.GetPostSplitInfo(postID)
	recs, err := splits.BuildEditionSplits2Hop(
		author,
		coAuthor,
		coAuthorBps,
		bounty.Sponsor,
		"",
		0,
		hop1,
		hop2,
		citationBps,
	)
	if err != nil {
		panic("bounty split error: " + err.Error())
	}
	allocs, err := splits.Compute(bounty.RewardUgnot, recs)
	if err != nil {
		panic("bounty compute error: " + err.Error())
	}

	realmAddr := cur.Address()
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if b.GetCoin(realmAddr, DefaultDenom) < bounty.RewardUgnot {
		panic("insufficient escrowed ugnot in bounty realm")
	}
	for _, a := range splits.Coalesce(allocs) {
		if a.Amount > 0 {
			b.SendCoins(realmAddr, a.Addr, chain.NewCoins(chain.NewCoin(DefaultDenom, a.Amount)))
		}
	}

	bounty.Status = "awarded"
	bounty.WinnerPostID = postID
	bounty.WinnerAddr = author
	totalEscrowedUgnot -= bounty.RewardUgnot
	totalAwardedUgnot += bounty.RewardUgnot

	chain.Emit(
		"BountyAwarded",
		"bountyId", strconv.FormatUint(bountyID, 10),
		"postId", strconv.FormatUint(postID, 10),
		"winner", author.String(),
		"rewardUgnot", strconv.FormatInt(bounty.RewardUgnot, 10),
	)
}

// CancelBounty refunds escrowed GNOT to Sponsor only if zero articles have been submitted.
func CancelBounty(cur realm, bountyID uint64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	bounty, ok := getBounty(bountyID)
	if !ok || bounty.Status != "open" {
		panic("bounty is not open")
	}
	caller := cur.Previous().Address()
	if caller != bounty.Sponsor {
		panic("only bounty sponsor can cancel")
	}
	if len(bounty.SubmissionPostIDs) > 0 {
		panic("cannot cancel bounty after articles have been submitted")
	}

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), bounty.Sponsor, chain.NewCoins(chain.NewCoin(DefaultDenom, bounty.RewardUgnot)))
	bounty.Status = "cancelled"
	totalEscrowedUgnot -= bounty.RewardUgnot

	chain.Emit(
		"BountyCancelled",
		"bountyId", strconv.FormatUint(bountyID, 10),
		"sponsor", bounty.Sponsor.String(),
	)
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

func GetBountyStatsJSON() string {
	openCount := 0
	bountiesTree.Iterate("", "", func(_ string, v any) bool {
		if v.(*Bounty).Status == "open" {
			openCount++
		}
		return false
	})
	return `{"totalBounties":` + strconv.Itoa(bountiesTree.Size()) +
		`,"openBounties":` + strconv.Itoa(openCount) +
		`,"totalEscrowedUgnot":` + strconv.FormatInt(totalEscrowedUgnot, 10) +
		`,"totalAwardedUgnot":` + strconv.FormatInt(totalAwardedUgnot, 10) + `}`
}

func GetBountiesJSON() string {
	return GetBountiesPageJSON(0, 100)
}

// GetBountiesPageJSON returns a bounded, AVL-paginated slice of research bounties (newest first).
func GetBountiesPageJSON(offset, limit int) string {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 100 {
		limit = 50
	}
	var b strings.Builder
	b.WriteByte('[')
	first := true
	seen := 0
	emitted := 0
	bountiesTree.ReverseIterate("", "", func(_ string, v any) bool {
		if seen < offset {
			seen++
			return false
		}
		if emitted >= limit {
			return true
		}
		seen++
		emitted++
		bt := v.(*Bounty)
		if !first {
			b.WriteByte(',')
		}
		first = false
		b.WriteString(`{"id":` + strconv.FormatUint(bt.ID, 10) +
			`,"sponsor":"` + bt.Sponsor.String() +
			`","title":"` + escJSON(bt.Title) +
			`","brief":"` + escJSON(bt.Brief) +
			`","tagsCsv":"` + escJSON(bt.TagsCSV) +
			`","rewardUgnot":` + strconv.FormatInt(bt.RewardUgnot, 10) +
			`,"status":"` + bt.Status +
			`","winnerPostId":` + strconv.FormatUint(bt.WinnerPostID, 10) +
			`,"winnerAddr":"` + bt.WinnerAddr.String() +
			`","createdHeight":` + strconv.FormatInt(bt.CreatedHeight, 10) +
			`,"submissions":[`)
		for j, pid := range bt.SubmissionPostIDs {
			if j > 0 {
				b.WriteByte(',')
			}
			b.WriteString(`{"postId":` + strconv.FormatUint(pid, 10) +
				`,"title":"` + escJSON(hub.GetPostTitle(pid)) +
				`","authorHandle":"` + escJSON(hub.GetPostAuthorHandle(pid)) + `"}`)
		}
		b.WriteString(`]}`)
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func Render(_ string) string {
	var b strings.Builder
	b.WriteString("# Byline Research Bounties\n\n")
	b.WriteString("On-chain escrowed editorial commissions with atomic 2-hop Citation Royalty payouts.\n\n")
	b.WriteString("| Total Bounties | Escrowed | Total Awarded |\n")
	b.WriteString("| :---: | :---: | :---: |\n")
	b.WriteString("| " + strconv.Itoa(bountiesTree.Size()) +
		" | " + svgcard.FormatGNOT(totalEscrowedUgnot) +
		" | " + svgcard.FormatGNOT(totalAwardedUgnot) + " |\n\n")
	if bountiesTree.Size() == 0 {
		b.WriteString("_No research bounties posted yet._\n")
		return b.String()
	}
	bountiesTree.ReverseIterate("", "", func(_ string, v any) bool {
		bt := v.(*Bounty)
		b.WriteString("### #" + strconv.FormatUint(bt.ID, 10) + " " + bt.Title + " (" + svgcard.FormatGNOT(bt.RewardUgnot) + " · " + bt.Status + ")\n\n")
		b.WriteString(bt.Brief + "\n\n")
		return false
	})
	return b.String()
}
