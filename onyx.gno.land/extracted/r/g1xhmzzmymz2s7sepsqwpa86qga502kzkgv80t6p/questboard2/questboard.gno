// Realm questboard is the Questboard notice board: posters stake a
// GNOT reward on a small job, the realm holds it in escrow, and the
// quest lifecycle — claim, submit, approve or reject, expire, review
// timeout — moves the coins. Settlement writes a permanent receipt and
// updates both parties' public settlement history.
//
// All lifecycle decisions live in the pure package gno.land/p/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/quest2;
// this realm only supplies storage, the caller, the height and the coins,
// and applies each transition in the same transaction that moves money.
package questboard2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/nt/markdown/sanitize/v0"
	quest "gno.land/p/g1xhmzzmymz2s7sepsqwpa86qga502kzkgv80t6p/quest2"
)

var (
	quests   []*quest.Quest
	receipts []*quest.Receipt
	stats    = map[address]*quest.Stats{}

	// liability is the total ugnot this realm owes to non-terminal
	// quests. Invariant: liability == sum of rewards over quests in
	// Open, Claimed or Submitted status, and the realm's ugnot balance
	// covers it.
	liability int64
)

// maxInt64 is the largest int64, named locally so height arithmetic
// can state its overflow checks without an extra import.
const maxInt64 = int64(9223372036854775807)

func getQuest(id uint64) *quest.Quest {
	// Compare in uint64: narrowing id to int first could wrap a huge
	// id negative and slip past the bounds check.
	if id == 0 || id > uint64(len(quests)) {
		panic("quest not found")
	}
	return quests[id-1]
}

func statsFor(a address) *quest.Stats {
	s, ok := stats[a]
	if !ok {
		s = &quest.Stats{}
		stats[a] = s
	}
	return s
}

func guard(q *quest.Quest, action quest.Action, actor address) {
	if r := quest.Guard(q, action, actor, runtime.ChainHeight()); r != "" {
		panic(r)
	}
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

// settle pays the claimant, closes the quest and records the receipt
// and both parties' history. Called by ApproveQuest and ResolveTimeout.
func settle(cur realm, q *quest.Quest) {
	pay(cur, q.Claimant, q.Reward)
	q.Status = quest.Paid
	liability -= q.Reward
	receipts = append(receipts, &quest.Receipt{
		QuestID: q.ID, Poster: q.Poster, Claimant: q.Claimant,
		Reward: q.Reward, Height: runtime.ChainHeight(), Proof: q.Proof,
	})
	s := statsFor(q.Claimant)
	s.Completed++
	s.Earned += q.Reward
}

// refund returns the escrow to the poster and closes the quest with
// the given terminal status. Called by CancelQuest and ExpireQuest.
func refund(cur realm, q *quest.Quest, status quest.Status) {
	pay(cur, q.Poster, q.Reward)
	q.Status = status
	liability -= q.Reward
}

// PostQuest stakes a new quest. The caller must send exactly the
// reward in ugnot with the call; the realm holds it in escrow until
// the quest settles, is cancelled, or expires.
func PostQuest(cur realm, title, desc string, reward, deadline, reviewPeriod int64) uint64 {
	// Coins attached to a call describe real escrow only when the
	// caller is a user calling directly; an intermediate realm could
	// otherwise spend this realm's pre-existing balance.
	if !cur.Previous().IsUserCall() {
		panic("only direct user calls can post quests")
	}
	return postQuest(cur, title, desc, reward, deadline, reviewPeriod)
}

// postQuest is PostQuest without the origin-shape guard, split out so
// package tests (which cannot produce a user-call frame) can exercise
// the escrow logic; the guard itself is covered by the filetests.
func postQuest(cur realm, title, desc string, reward, deadline, reviewPeriod int64) uint64 {
	poster := cur.Previous().Address()
	h := runtime.ChainHeight()
	if r := quest.ValidateNew(title, desc, reward, deadline, reviewPeriod, h); r != "" {
		panic(r)
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount != reward {
		panic("send exactly the reward in ugnot")
	}
	q := &quest.Quest{
		ID: uint64(len(quests)) + 1, Poster: poster,
		Title: title, Description: desc, Reward: reward,
		Status: quest.Open, CreatedHeight: h,
		Deadline: deadline, ReviewPeriod: reviewPeriod,
	}
	quests = append(quests, q)
	liability += reward
	s := statsFor(poster)
	s.Funded++
	s.FundedTotal += reward
	return q.ID
}

// ClaimQuest takes an open quest. The poster cannot claim their own.
func ClaimQuest(cur realm, id uint64) {
	q := getQuest(id)
	guard(q, quest.Claim, cur.Previous().Address())
	q.Claimant = cur.Previous().Address()
	q.Status = quest.Claimed
}

// SubmitQuest hands in the work with a short proof reference (a link
// or content hash, at most quest.MaxProofLen characters). It starts
// the poster's review period.
func SubmitQuest(cur realm, id uint64, proof string) {
	if len(proof) > quest.MaxProofLen {
		panic("proof reference too long")
	}
	q := getQuest(id)
	guard(q, quest.Submit, cur.Previous().Address())
	// ValidateNew bounds ReviewPeriod at posting; assert the bound
	// again here so h + ReviewPeriod can never overflow int64 even
	// if a record somehow bypassed posting validation.
	if q.ReviewPeriod < 0 || q.ReviewPeriod > quest.MaxReviewPeriod {
		panic("review period out of bounds")
	}
	h := runtime.ChainHeight()
	// Belt and braces: with ReviewPeriod bounded above, this addition
	// can only overflow if the chain height itself nears int64 range,
	// but the property is cheap to state exactly.
	if h > maxInt64-q.ReviewPeriod {
		panic("review deadline overflow")
	}
	q.Status = quest.Submitted
	q.SubmittedHeight = h
	q.ReviewDeadline = h + q.ReviewPeriod
	q.Proof = proof
}

// ApproveQuest releases the escrow to the claimant.
func ApproveQuest(cur realm, id uint64) {
	q := getQuest(id)
	guard(q, quest.Approve, cur.Previous().Address())
	settle(cur, q)
}

// RejectQuest sends a submitted quest back to open, clearing the
// claim. Bounded by quest.MaxRejections and by the quest deadline.
func RejectQuest(cur realm, id uint64) {
	q := getQuest(id)
	guard(q, quest.Reject, cur.Previous().Address())
	q.Rejections++
	q.Status = quest.Open
	q.Claimant = ""
	q.Proof = ""
	q.SubmittedHeight = 0
	q.ReviewDeadline = 0
}

// CancelQuest closes an open quest and refunds the poster. A claimed
// or submitted quest can never be cancelled.
func CancelQuest(cur realm, id uint64) {
	q := getQuest(id)
	guard(q, quest.Cancel, cur.Previous().Address())
	refund(cur, q, quest.Cancelled)
}

// ExpireQuest refunds the poster of an open or claimed quest whose
// deadline has passed. Anyone may call it, so a squatted claim never
// needs the poster online to clear.
func ExpireQuest(cur realm, id uint64) {
	q := getQuest(id)
	guard(q, quest.Expire, cur.Previous().Address())
	refund(cur, q, quest.Expired)
}

// ResolveTimeout pays the claimant of a submitted quest whose review
// period has run out without an approval or rejection. The poster had
// the full review period to act; silence settles the quest.
func ResolveTimeout(cur realm, id uint64) {
	q := getQuest(id)
	guard(q, quest.ResolveTimeout, cur.Previous().Address())
	settle(cur, q)
}

// Liability returns the total ugnot currently held in escrow.
func Liability() int64 {
	return liability
}

// QuestCount returns how many quests have ever been posted.
func QuestCount() int {
	return len(quests)
}

func gnot(ugnot int64) string {
	return strconv.FormatInt(ugnot, 10) + "ugnot"
}

func questLine(q *quest.Quest) string {
	// Titles are poster-supplied: sanitize before rendering them into
	// the board's markdown, so a title cannot inject layout or links.
	return "- #" + strconv.FormatUint(q.ID, 10) + " [" + q.Status.String() + "] " +
		sanitize.InlineText(q.Title) + " — " + gnot(q.Reward) + ", poster " + string(q.Poster) +
		", deadline " + strconv.FormatInt(q.Deadline, 10)
}

// Render serves the board: "" is the board itself, "quest/<id>" one
// quest, "profile/<address>" one member's settlement history, and
// "leaderboard" the top earners.
func Render(path string) string {
	if strings.HasPrefix(path, "quest/") {
		id, err := strconv.ParseUint(strings.TrimPrefix(path, "quest/"), 10, 64)
		if err != nil || id == 0 || id > uint64(len(quests)) {
			return "no such quest"
		}
		q := quests[id-1]
		out := "# Quest #" + strconv.FormatUint(q.ID, 10) + ": " + sanitize.InlineText(q.Title) + "\n\n" +
			"- status: " + q.Status.String() + "\n" +
			"- reward: " + gnot(q.Reward) + "\n" +
			"- poster: " + string(q.Poster) + "\n" +
			"- deadline: " + strconv.FormatInt(q.Deadline, 10) + "\n"
		if q.Claimant != "" {
			out += "- claimant: " + string(q.Claimant) + "\n"
		}
		if q.Proof != "" {
			out += "- proof: " + sanitize.InlineText(q.Proof) + "\n"
		}
		if q.Description != "" {
			out += "\n" + sanitize.InlineText(q.Description) + "\n"
		}
		return out
	}
	if strings.HasPrefix(path, "profile/") {
		a := address(strings.TrimPrefix(path, "profile/"))
		s, ok := stats[a]
		if !ok {
			return "no history for " + string(a)
		}
		return "# Profile " + string(a) + "\n\n" +
			"- quests completed: " + strconv.Itoa(s.Completed) + "\n" +
			"- earned: " + gnot(s.Earned) + "\n" +
			"- quests funded: " + strconv.Itoa(s.Funded) + "\n" +
			"- funded: " + gnot(s.FundedTotal) + "\n"
	}
	if path == "leaderboard" {
		type row struct {
			addr   address
			earned int64
			done   int
		}
		rows := []row{}
		for a, s := range stats {
			if s.Completed > 0 {
				rows = append(rows, row{a, s.Earned, s.Completed})
			}
		}
		// Insertion sort: earned descending, address ascending on ties.
		for i := 1; i < len(rows); i++ {
			for j := i; j > 0; j-- {
				a, b := rows[j-1], rows[j]
				if b.earned > a.earned || (b.earned == a.earned && b.addr < a.addr) {
					rows[j-1], rows[j] = b, a
				} else {
					break
				}
			}
		}
		out := "# Leaderboard — verified settlement history\n\n"
		if len(rows) == 0 {
			return out + "No settled quests yet.\n"
		}
		for i, r := range rows {
			if i >= 10 {
				break
			}
			out += strconv.Itoa(i+1) + ". " + string(r.addr) + " — " +
				gnot(r.earned) + " earned across " + strconv.Itoa(r.done) + " quests\n"
		}
		return out
	}
	out := "# Questboard — the tavern notice board\n\n" +
		"Post a quest and stake its reward; the board holds the stake until the work is approved. " +
		"Escrow held now: " + gnot(liability) + " across " + strconv.Itoa(len(quests)) + " quests.\n\n## Open quests\n\n"
	open := 0
	for _, q := range quests {
		if q.Status == quest.Open {
			out += questLine(q) + "\n"
			open++
		}
	}
	if open == 0 {
		out += "None — post the first one.\n"
	}
	return out
}
