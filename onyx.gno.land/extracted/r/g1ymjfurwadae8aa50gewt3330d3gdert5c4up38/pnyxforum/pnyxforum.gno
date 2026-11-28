// Package pnyxforum is the on-chain discussion layer for Pnyx:
// a comment thread per GovDAO proposal (gno.land/r/gov/dao),
// with tipping and a burn.
//
// Anyone can comment on any proposal that exists in the DAO. Posting
// costs exactly postFee (0.25 GNOT), which stays locked in this realm
// forever and is tracked by burned: there is no withdraw function, so
// the fee is out of circulation for good. Tipping sends GNOT straight
// to a comment's author, in full, with no cut taken.
//
// Payments follow the rule in the Gno repo's own AGENTS.md and the
// valopers realm: a paid call must be a direct user call, checked with
// cur.Previous().IsUserCall(), because unsafe.OriginSend() reports the
// transaction's declared send envelope, not what this realm received.
// A maketx run script could otherwise declare a send that never lands
// here. On top of the envelope check, every paid call also checks the
// realm's own balance against the amounts it already owes (burned fees
// plus the incoming payment), so a call only succeeds when the coins
// actually arrived.
//
// DEV-KEY DEPLOY staging copy (2026-11-28): this copy deploys under the
// dev key address (g1ymjfurwadae8aa50gewt3330d3gdert5c4up38), so its
// package path is gno.land/r/<DEV_ADDRESS>/pnyxforum. The canonical repo
// copy still names the Adena address.
package pnyxforum

import (
	"strconv"
	"strings"

	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"

	"gno.land/p/nt/markdown/sanitize/v0"
	dao "gno.land/r/gov/dao"
)

// Limits and economics. Amounts are in ugnot: 1 GNOT is 1,000,000 ugnot.
const (
	denom         = "ugnot"
	postFee       = 250000 // 0.25 GNOT per comment, locked as burned
	minTip        = 100000 // 0.1 GNOT minimum tip, about half a cent
	maxCommentLen = 500
	maxListCount  = 20
)

// Comment is one comment on one GovDAO proposal.
type Comment struct {
	ID         int
	ProposalID int64
	Author     address
	Text       string
	Tips       int64 // total tips received, in ugnot
	Height     int64 // block height the comment was posted at
}

var (
	comments     []Comment
	nextCommentID int
	burned       int64 // total post fees locked in this realm, in ugnot
)

// The caller of a crossing function is cur.Previous(). A direct user
// call is required: a realm calling us would post or tip as its own
// realm address, which is never what a user asked for, and the send
// envelope only lands here on a direct call. The check is inlined in
// each crossing function because Gno only allows cur (or cross(rlm))
// as the first argument to a crossing function, so a helper cannot
// receive the caller realm as an argument.
func callerIsUser(cur realm) bool {
	return cur.Previous().IsUserCall()
}

// proposalExists reports whether pid is a real GovDAO proposal. It
// reads the DAO through its public pure read, which any realm can call
// directly without cross-call syntax, so a thread can never be opened
// on a proposal that does not exist.
func proposalExists(pid int64) bool {
	_, err := dao.GetProposal(dao.ProposalID(pid))
	return err == nil
}

// paidCall checks the send envelope of a paid crossing call: exactly
// one coin, in ugnot, of at least minAmount. It must be paired with a
// balance check against the realm's own banker balance (see
// receivedCoins), because the envelope alone proves intent, not
// receipt.
func paidCall(cur realm, minAmount int64) chain.Coins {
	if !callerIsUser(cur) {
		panic("only a direct user call is allowed")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount < minAmount {
		panic("payment must be at least " + strconv.FormatInt(minAmount, 10) + "ugnot")
	}
	return sent
}

// receivedCoins returns true when the realm's own balance covers every
// coin it already owes (burned post fees) plus the incoming payment.
// On a real chain a direct maketx call moves the send envelope to the
// realm before the function runs, so this is the receipt check that
// turns the envelope into proof the coins arrived.
func receivedCoins(cur realm, amount int64) bool {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	return b.GetCoin(cur.Address(), denom) >= burned+amount
}

// PostComment posts a comment on a GovDAO proposal and returns its
// comment id. It costs exactly postFee, which stays locked in this
// realm forever and is added to burned.
func PostComment(cur realm, proposalID int64, text string) int {
	if proposalID < 0 {
		panic("proposal id must be positive")
	}
	if text == "" {
		panic("comment text must not be empty")
	}
	if len(text) > maxCommentLen {
		panic("comment is too long")
	}
	if !proposalExists(proposalID) {
		panic("proposal does not exist")
	}
	sent := paidCall(cur, postFee)
	if sent[0].Amount != postFee {
		panic("post fee is exactly 250000ugnot")
	}
	if !receivedCoins(cur, postFee) {
		panic("post fee did not arrive")
	}
	burned += postFee
	id := nextCommentID
	nextCommentID++
	comments = append(comments, Comment{
		ID:         id,
		ProposalID: proposalID,
		Author:     cur.Previous().Address(),
		Text:       text,
		Tips:       0,
		Height:     runtime.ChainHeight(),
	})
	return id
}

// TipComment sends a tip to a comment's author, in full, and returns
// the comment's new total tips. The tipper cannot tip their own
// comment.
func TipComment(cur realm, commentID int) int64 {
	if commentID < 0 || commentID >= len(comments) {
		panic("comment id out of range")
	}
	sent := paidCall(cur, minTip)
	amount := sent[0].Amount
	author := comments[commentID].Author
	if cur.Previous().Address() == author {
		panic("cannot tip your own comment")
	}
	if !receivedCoins(cur, amount) {
		panic("tip did not arrive")
	}
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), author, chain.Coins{chain.NewCoin(denom, amount)})
	comments[commentID].Tips += amount
	return comments[commentID].Tips
}

// CommentCount returns the number of comments posted.
func CommentCount() int {
	return len(comments)
}

// CommentCountFor returns the number of comments on one proposal.
func CommentCountFor(proposalID int64) int {
	n := 0
	for _, c := range comments {
		if c.ProposalID == proposalID {
			n++
		}
	}
	return n
}

// GetComment returns the comment with the given id.
func GetComment(id int) Comment {
	if id < 0 || id >= len(comments) {
		panic("comment id out of range")
	}
	return comments[id]
}

// CommentsFor returns up to count comments on one proposal, newest
// first. Count is capped so one call cannot ask for an unbounded list.
func CommentsFor(proposalID int64, offset, count int) []Comment {
	if count < 0 {
		count = 0
	}
	if count > maxListCount {
		count = maxListCount
	}
	if offset < 0 {
		offset = 0
	}
	out := []Comment{}
	seen := 0
	for i := len(comments) - 1; i >= 0 && len(out) < count; i-- {
		if comments[i].ProposalID != proposalID {
			continue
		}
		if seen < offset {
			seen++
			continue
		}
		out = append(out, comments[i])
	}
	return out
}

// LatestComments returns up to count comments across all proposals,
// newest first. Count is capped so one call cannot ask for an
// unbounded list.
func LatestComments(count int) []Comment {
	if count < 0 {
		count = 0
	}
	if count > maxListCount {
		count = maxListCount
	}
	out := []Comment{}
	for i := len(comments) - 1; i >= 0 && len(out) < count; i-- {
		out = append(out, comments[i])
	}
	return out
}

// Burned returns the total post fees locked in this realm, in ugnot.
// There is no withdraw function, so this amount is out of circulation
// for good.
func Burned() int64 {
	return burned
}

// TotalTips returns the total tips sent to comment authors, in ugnot.
func TotalTips() int64 {
	total := int64(0)
	for _, c := range comments {
		total += c.Tips
	}
	return total
}

// formatGnot renders an ugnot amount as GNOT with 6 decimals.
func formatGnot(amount int64) string {
	whole := amount / 1000000
	frac := amount % 1000000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	return strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// Render renders the realm as markdown. The path comes from the URL
// and is attacker-controlled, so nothing from it is ever written raw:
// ids are parsed as numbers and every stored string goes through the
// sanitizer.
func Render(path string) string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) == 1 && parts[0] == "" {
		return renderHome()
	}
	switch parts[0] {
	case "proposal":
		if len(parts) == 2 {
			return renderProposal(parts[1])
		}
		return renderProposalList()
	case "comment":
		if len(parts) == 2 {
			return renderComment(parts[1])
		}
		return "# Not found\n\nNo page here: " + sanitize.HTMLEscape(path) + "\n"
	default:
		return "# Not found\n\nNo page here: " + sanitize.HTMLEscape(path) + "\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Pnyx Forum\n\n")
	b.WriteString("On-chain discussion for GovDAO proposals. Posting costs 0.25 GNOT, which is burned. Tips must be at least 0.1 GNOT and go to the author in full.\n\n")
	b.WriteString("Comments: " + strconv.Itoa(CommentCount()) + "\n\n")
	b.WriteString("Burned: " + formatGnot(Burned()) + "\n\n")
	b.WriteString("Tips paid: " + formatGnot(TotalTips()) + "\n\n")
	latest := LatestComments(5)
	if len(latest) == 0 {
		b.WriteString("No comments yet.\n")
		return b.String()
	}
	b.WriteString("## Latest comments\n\n")
	for _, c := range latest {
		b.WriteString("- Comment #" + strconv.Itoa(c.ID) + " - Prop #" + strconv.FormatInt(c.ProposalID, 10) + " - " + sanitize.InlineText(c.Text) + "\n")
	}
	return b.String()
}

func renderProposalList() string {
	var b strings.Builder
	b.WriteString("# Proposals with discussion\n\n")
	if len(comments) == 0 {
		b.WriteString("No comments yet.\n")
		return b.String()
	}
	seen := map[int64]bool{}
	for _, c := range LatestComments(maxListCount) {
		if seen[c.ProposalID] {
			continue
		}
		seen[c.ProposalID] = true
		b.WriteString("- Prop #" + strconv.FormatInt(c.ProposalID, 10) + " - " + strconv.Itoa(CommentCountFor(c.ProposalID)) + " comments\n")
	}
	return b.String()
}

func renderProposal(idPart string) string {
	pid, err := strconv.ParseInt(idPart, 10, 64)
	if err != nil || pid < 0 {
		return "# Not found\n\nNo proposal with id: " + sanitize.HTMLEscape(idPart) + "\n"
	}
	list := CommentsFor(pid, 0, maxListCount)
	var b strings.Builder
	b.WriteString("# Discussion - Prop #" + strconv.FormatInt(pid, 10) + "\n\n")
	if len(list) == 0 {
		b.WriteString("No comments yet. Posting costs 0.25 GNOT, which is burned.\n")
		return b.String()
	}
	for _, c := range list {
		b.WriteString("## Comment #" + strconv.Itoa(c.ID) + "\n\n")
		b.WriteString(sanitize.Block(c.Text) + "\n\n")
		b.WriteString("By " + sanitize.InlineCode(c.Author.String()) + " - Tips: " + formatGnot(c.Tips) + "\n\n")
	}
	return b.String()
}

func renderComment(idPart string) string {
	id, err := strconv.Atoi(idPart)
	if err != nil {
		return "# Not found\n\nNo comment with id: " + sanitize.HTMLEscape(idPart) + "\n"
	}
	if id < 0 || id >= len(comments) {
		return "# Not found\n\nNo comment with id: " + strconv.Itoa(id) + "\n"
	}
	c := comments[id]
	var b strings.Builder
	b.WriteString("# Comment #" + strconv.Itoa(c.ID) + " - Prop #" + strconv.FormatInt(c.ProposalID, 10) + "\n\n")
	b.WriteString(sanitize.Block(c.Text) + "\n\n")
	b.WriteString("By " + sanitize.InlineCode(c.Author.String()) + " - Tips: " + formatGnot(c.Tips) + "\n")
	return b.String()
}
