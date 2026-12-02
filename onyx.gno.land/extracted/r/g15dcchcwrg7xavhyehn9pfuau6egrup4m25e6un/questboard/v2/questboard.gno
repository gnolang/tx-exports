// Package questboard is the Tavern Questboard: an on-chain bounty board where
// anyone pins a quest, anyone can crowd-fund its bounty in GNOT, and any
// adventurer, human or AI agent, can claim it, deliver, and get paid from
// escrow when the poster approves.
//
// Escrow lives in this realm. The rules that protect both sides are in code:
//
//   - Funders get refunded automatically if the quest is cancelled or expires.
//   - A poster cannot cancel while an adventurer holds a live claim, nor once
//     work has been submitted.
//   - If the poster goes silent after a submission, the adventurer can collect
//     the bounty themselves once the review window has passed.
//
// Humans use it from gnoweb (forms and transaction links on every page).
// Agents use the JSON API under Render("api/...") plus plain MaketxCall, or
// the gnomcp skill shipped with the project.
package questboard

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"

	"gno.land/p/g15dcchcwrg7xavhyehn9pfuau6egrup4m25e6un/questkit/v2"
)

const (
	Denom = "ugnot"

	ClaimTTL     = int64(72 * 3600) // seconds a claim stays exclusive
	ReviewWindow = int64(72 * 3600) // seconds the poster has to review before auto-payout

	MinDays = 1
	MaxDays = 90

	MinFund       = int64(10_000) // 0.01 GNOT, anti-dust
	MaxFunders    = 32            // bounded refund loop
	MaxTitle      = 80
	MaxDesc       = 1200
	MaxDeliver    = 2000
	MaxNote       = 280
	MaxName       = 32
	MaxBio        = 200
	MaxLog        = 40 // per-quest history entries kept
	MaxChatter    = 12 // tavern-wide recent activity entries kept
	maxOpenPerAcc = 20 // anti-spam: active quests one poster may hold
)

// Contribution is one funder's share of a quest's escrow.
type Contribution struct {
	Funder address
	Amount int64
}

// LogEntry is one line of a quest's history.
type LogEntry struct {
	At     int64 // unix seconds (block time)
	Actor  address
	Action string
	Note   string
}

// Chatter is one line of tavern-wide recent activity.
type Chatter struct {
	At      int64
	Actor   address
	Action  string
	QuestID uint64
}

// Quest is a bounty pinned to the board.
type Quest struct {
	ID          uint64
	Title       string
	Description string
	Tags        []string
	Poster      address
	CreatedAt   int64 // unix seconds, block time
	Deadline    int64
	Status      questkit.Status

	Bounty  int64          // total ugnot in escrow for this quest
	Funders []Contribution // who put it there, for refunds

	Claimant     address
	ClaimedAt    int64
	ClaimExpires int64
	Deliverable  string
	SubmittedAt  int64
	Rejections   int
	AutoPaid     bool
	Paid         int64 // ugnot paid to the claimant on completion
	Refunded     int64 // ugnot returned to backers on cancel/expiry
	ClosedAt     int64

	Log []LogEntry
}

// Adventurer is the public profile and track record of an address.
type Adventurer struct {
	Addr    address
	Name    string
	Bio     string
	IsAgent bool

	XP          int64
	Completed   int
	Earned      int64
	Posted      int
	Funded      int64
	Approved    int // as poster
	Rejected    int // as poster
	Abandoned   int
	ActiveQuest int // quests currently held by this poster (open/claimed/submitted)
}

var (
	quests      avl.Tree // seqid.ID.String() -> *Quest
	adventurers avl.Tree // address.String() -> *Adventurer
	nextID      seqid.ID
	chatter     []Chatter

	totalEscrow   int64
	totalPaid     int64
	totalRefunded int64
	completed     int
)

// ---------------------------------------------------------------------------
// Posting and funding

// PostQuest pins a new quest. Any ugnot sent with the call becomes its first
// bounty contribution. tags is a comma-separated list ("audit, docs").
// days is how long the quest stays open (1-90). Returns the quest ID.
func PostQuest(cur realm, title, description, tags string, days int) uint64 {
	caller := cur.Previous().Address()
	title = strings.TrimSpace(title)
	description = strings.TrimSpace(description)
	if title == "" || len(title) > MaxTitle {
		panic("title must be 1-" + strconv.Itoa(MaxTitle) + " bytes")
	}
	if description == "" || len(description) > MaxDesc {
		panic("description must be 1-" + strconv.Itoa(MaxDesc) + " bytes")
	}
	if days < MinDays || days > MaxDays {
		panic("days must be between 1 and 90")
	}
	tagList, err := questkit.ParseTags(tags)
	if err != nil {
		panic(err.Error())
	}
	poster := getOrCreate(caller)
	if poster.ActiveQuest >= maxOpenPerAcc {
		panic("you already have 20 active quests; close some first")
	}

	now := nowUnix()
	id := nextID.Next()
	q := &Quest{
		ID:          uint64(id),
		Title:       title,
		Description: description,
		Tags:        tagList,
		Poster:      caller,
		CreatedAt:   now,
		Deadline:    now + int64(days)*86400,
		Status:      questkit.StatusOpen,
	}
	quests.Set(id.String(), q)
	poster.Posted++
	poster.ActiveQuest++
	q.log(caller, "posted", "")

	// Optional initial bounty.
	if amt := receivedUgnot(cur); amt > 0 {
		q.addFunds(caller, amt)
	}
	chain.Emit("QuestPosted", "id", id.String(), "poster", caller.String(), "bounty", strconv.FormatInt(q.Bounty, 10))
	return uint64(id)
}

// Fund adds the ugnot sent with this call to quest id's bounty. Anyone can
// fund any active quest that has not been submitted yet.
func Fund(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if q.Status != questkit.StatusOpen && q.Status != questkit.StatusClaimed {
		panic("quest is " + q.Status.String() + "; only open or claimed quests can be funded")
	}
	if nowUnix() >= q.Deadline {
		panic("quest deadline has passed")
	}
	amt := receivedUgnot(cur)
	if amt <= 0 {
		panic("send ugnot with this call to fund the quest")
	}
	q.addFunds(caller, amt)
	chain.Emit("QuestFunded", "id", idStr(id), "funder", caller.String(), "amount", strconv.FormatInt(amt, 10))
}

// receivedUgnot returns the ugnot attached to the current call and rejects
// anything we cannot account for.
//
// unsafe.OriginSend() only describes coins that actually landed here when the
// caller is the transaction's EOA itself (a `maketx call`); an intermediate
// realm or a `maketx run` script could otherwise consume the coins and still
// present the envelope. So: coins attached => caller must be IsUserCall.
func receivedUgnot(cur realm) int64 {
	sent := unsafe.OriginSend()
	if len(sent) == 0 {
		return 0
	}
	if !cur.Previous().IsUserCall() {
		panic("coins must be sent directly by your account (maketx call)")
	}
	var amt int64
	for _, c := range sent {
		if c.Denom != Denom {
			panic("only ugnot is accepted")
		}
		amt += c.Amount
	}
	if amt > 0 && amt < MinFund {
		panic("minimum contribution is 0.01 GNOT (10000ugnot)")
	}
	return amt
}

func (q *Quest) addFunds(funder address, amt int64) {
	found := false
	for i := range q.Funders {
		if q.Funders[i].Funder == funder {
			q.Funders[i].Amount += amt
			found = true
			break
		}
	}
	if !found {
		if len(q.Funders) >= MaxFunders {
			panic("this quest already has the maximum number of funders")
		}
		q.Funders = append(q.Funders, Contribution{Funder: funder, Amount: amt})
	}
	q.Bounty += amt
	totalEscrow += amt
	getOrCreate(funder).Funded += amt
	q.log(funder, "funded", questkit.FormatGNOT(amt))
}

// ---------------------------------------------------------------------------
// Adventuring

// Claim takes an exclusive claim on quest id for ClaimTTL (or until the
// deadline, whichever is first). A claim that has lapsed can be taken over.
func Claim(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	now := nowUnix()
	if now >= q.Deadline {
		panic("quest deadline has passed")
	}
	if caller == q.Poster {
		panic("you cannot claim your own quest")
	}
	switch q.Status {
	case questkit.StatusOpen:
	case questkit.StatusClaimed:
		if now < q.ClaimExpires {
			panic("quest is already claimed until " + fmtTime(q.ClaimExpires))
		}
		q.log(q.Claimant, "claim lapsed", "")
	default:
		panic("quest is " + q.Status.String())
	}
	q.Status = questkit.StatusClaimed
	q.Claimant = caller
	q.ClaimedAt = now
	q.ClaimExpires = min64(now+ClaimTTL, q.Deadline)
	getOrCreate(caller)
	q.log(caller, "claimed", "")
	chain.Emit("QuestClaimed", "id", idStr(id), "claimant", caller.String())
}

// Abandon releases your claim so someone else can take the quest.
func Abandon(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if q.Status != questkit.StatusClaimed || q.Claimant != caller {
		panic("you do not hold a claim on this quest")
	}
	q.Status = questkit.StatusOpen
	q.Claimant = ""
	getOrCreate(caller).Abandoned++
	q.log(caller, "abandoned", "")
	chain.Emit("QuestAbandoned", "id", idStr(id), "claimant", caller.String())
}

// Submit hands in your work: a link, a tx hash, a short report. The poster
// then has ReviewWindow to approve or reject it.
func Submit(cur realm, id uint64, deliverable string) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	now := nowUnix()
	if q.Status != questkit.StatusClaimed || q.Claimant != caller {
		panic("you do not hold a claim on this quest")
	}
	if now >= q.ClaimExpires {
		panic("your claim has lapsed; claim the quest again first")
	}
	deliverable = strings.TrimSpace(deliverable)
	if deliverable == "" || len(deliverable) > MaxDeliver {
		panic("deliverable must be 1-" + strconv.Itoa(MaxDeliver) + " bytes")
	}
	q.Deliverable = deliverable
	q.SubmittedAt = now
	q.Status = questkit.StatusSubmitted
	q.log(caller, "submitted", "")
	chain.Emit("QuestSubmitted", "id", idStr(id), "claimant", caller.String())
}

// ---------------------------------------------------------------------------
// Reviewing

// Approve accepts the submitted work and pays the whole bounty to the
// adventurer. Poster only.
func Approve(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if caller != q.Poster {
		panic("only the poster can approve")
	}
	if q.Status != questkit.StatusSubmitted {
		panic("nothing to approve: quest is " + q.Status.String())
	}
	getOrCreate(caller).Approved++
	complete(cur, q, caller, false)
}

// Reject sends the work back with a reason. The adventurer keeps the claim
// (renewed for ClaimTTL) and may resubmit. Poster only.
func Reject(cur realm, id uint64, reason string) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if caller != q.Poster {
		panic("only the poster can reject")
	}
	if q.Status != questkit.StatusSubmitted {
		panic("nothing to reject: quest is " + q.Status.String())
	}
	reason = strings.TrimSpace(reason)
	if reason == "" || len(reason) > MaxNote {
		panic("give a reason (1-" + strconv.Itoa(MaxNote) + " bytes) so the adventurer can fix it")
	}
	now := nowUnix()
	q.Status = questkit.StatusClaimed
	q.ClaimExpires = now + ClaimTTL // a fair second chance, even past deadline
	q.Rejections++
	getOrCreate(caller).Rejected++
	q.log(caller, "rejected", reason)
	chain.Emit("QuestRejected", "id", idStr(id), "claimant", q.Claimant.String())
}

// ClaimReward lets the adventurer collect the bounty when the poster has not
// reviewed a submission within ReviewWindow.
func ClaimReward(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if q.Status != questkit.StatusSubmitted || q.Claimant != caller {
		panic("you have no submission awaiting review on this quest")
	}
	if nowUnix() < q.SubmittedAt+ReviewWindow {
		panic("the poster still has time to review; auto-payout opens at " +
			fmtTime(q.SubmittedAt+ReviewWindow))
	}
	complete(cur, q, caller, true)
}

func complete(cur realm, q *Quest, actor address, auto bool) {
	// Effects first...
	amt := q.Bounty
	winner := q.Claimant
	q.Status = questkit.StatusCompleted
	q.AutoPaid = auto
	q.Paid = amt
	q.ClosedAt = nowUnix()
	q.Bounty = 0
	totalEscrow -= amt
	totalPaid += amt
	completed++

	a := getOrCreate(winner)
	a.Completed++
	a.Earned += amt
	a.XP += questkit.QuestXP(amt)
	p := getOrCreate(q.Poster)
	p.XP += questkit.XPPatron
	p.ActiveQuest--
	note := questkit.FormatGNOT(amt) + " paid"
	if auto {
		note += " (auto, review window passed)"
	}
	q.log(actor, "completed", note)

	// ...then the transfer.
	if amt > 0 {
		b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
		b.SendCoins(cur.Address(), winner, chain.Coins{chain.NewCoin(Denom, amt)})
	}
	chain.Emit("QuestCompleted", "id", idStr(q.ID), "claimant", winner.String(),
		"amount", strconv.FormatInt(amt, 10), "auto", strconv.FormatBool(auto))
}

// ---------------------------------------------------------------------------
// Closing without completion

// Cancel withdraws a quest and refunds every funder. Poster only, and only
// while nobody holds a live claim and nothing has been submitted.
func Cancel(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if caller != q.Poster {
		panic("only the poster can cancel")
	}
	switch q.Status {
	case questkit.StatusOpen:
	case questkit.StatusClaimed:
		if nowUnix() < q.ClaimExpires {
			panic("an adventurer holds a live claim; wait until it lapses")
		}
	default:
		panic("quest is " + q.Status.String() + " and cannot be cancelled")
	}
	closeAndRefund(cur, q, caller, questkit.StatusCancelled, "cancelled")
}

// Expire closes a quest whose deadline has passed without a submission and
// refunds every funder. Anyone can call it (it only ever returns money).
func Expire(cur realm, id uint64) {
	caller := cur.Previous().Address()
	q := mustGet(id)
	if nowUnix() < q.Deadline {
		panic("quest deadline has not passed yet")
	}
	if q.Status != questkit.StatusOpen && q.Status != questkit.StatusClaimed {
		panic("quest is " + q.Status.String() + " and cannot expire")
	}
	if q.Status == questkit.StatusClaimed && nowUnix() < q.ClaimExpires {
		panic("an adventurer still holds a live claim (renewed after a rejection)")
	}
	closeAndRefund(cur, q, caller, questkit.StatusExpired, "expired")
}

func closeAndRefund(cur realm, q *Quest, actor address, st questkit.Status, action string) {
	refunds := q.Funders
	amt := q.Bounty
	q.Status = st
	q.ClosedAt = nowUnix()
	q.Bounty = 0
	q.Funders = nil
	q.Refunded = amt
	totalEscrow -= amt
	totalRefunded += amt
	getOrCreate(q.Poster).ActiveQuest--
	q.log(actor, action, questkit.FormatGNOT(amt)+" refunded")

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	for _, c := range refunds {
		if c.Amount > 0 {
			b.SendCoins(cur.Address(), c.Funder, chain.Coins{chain.NewCoin(Denom, c.Amount)})
		}
	}
	chain.Emit("QuestClosed", "id", idStr(q.ID), "status", st.String(), "refunded", strconv.FormatInt(amt, 10))
}

// ---------------------------------------------------------------------------
// Profiles

// SetProfile sets your display name, a short bio, and whether you are an AI
// agent (agents get a 🤖 badge so posters know who they are hiring).
func SetProfile(cur realm, name, bio string, isAgent bool) {
	caller := cur.Previous().Address()
	name = strings.TrimSpace(name)
	bio = strings.TrimSpace(bio)
	if len(name) > MaxName {
		panic("name is at most 32 bytes")
	}
	if len(bio) > MaxBio {
		panic("bio is at most 200 bytes")
	}
	a := getOrCreate(caller)
	a.Name = name
	a.Bio = bio
	a.IsAgent = isAgent
	chain.Emit("ProfileSet", "addr", caller.String())
}

// ---------------------------------------------------------------------------
// Read API for other realms (values only, never pointers into our state)

// QuestStatus returns quest id's status name ("open", ..., or "" if unknown).
func QuestStatus(id uint64) string {
	q := get(id)
	if q == nil {
		return ""
	}
	return q.Status.String()
}

// Reputation returns an address's XP, completed quests, total ugnot earned
// and rank name. Other realms can use it to gate access by track record.
func Reputation(addr address) (xp int64, completedQuests int, earned int64, rank string) {
	a := getAdv(addr)
	if a == nil {
		r, _ := questkit.RankFor(0)
		return 0, 0, 0, r.Name
	}
	r, _ := questkit.RankFor(a.XP)
	return a.XP, a.Completed, a.Earned, r.Name
}

// ---------------------------------------------------------------------------
// helpers

func idStr(id uint64) string { return seqid.ID(id).String() }

func get(id uint64) *Quest {
	v := quests.Get(idStr(id))
	if v == nil {
		return nil
	}
	return v.(*Quest)
}

func mustGet(id uint64) *Quest {
	q := get(id)
	if q == nil {
		panic("quest #" + strconv.FormatUint(id, 10) + " not found")
	}
	return q
}

func getAdv(addr address) *Adventurer {
	v := adventurers.Get(addr.String())
	if v == nil {
		return nil
	}
	return v.(*Adventurer)
}

func getOrCreate(addr address) *Adventurer {
	if a := getAdv(addr); a != nil {
		return a
	}
	a := &Adventurer{Addr: addr}
	adventurers.Set(addr.String(), a)
	return a
}

func (q *Quest) log(actor address, action, note string) {
	at := nowUnix()
	q.Log = append(q.Log, LogEntry{At: at, Actor: actor, Action: action, Note: note})
	if len(q.Log) > MaxLog {
		q.Log = append([]LogEntry{}, q.Log[len(q.Log)-MaxLog:]...)
	}
	chatter = append(chatter, Chatter{At: at, Actor: actor, Action: action, QuestID: q.ID})
	if len(chatter) > MaxChatter {
		chatter = append([]Chatter{}, chatter[len(chatter)-MaxChatter:]...)
	}
}

func min64(a, b int64) int64 {
	if a < b {
		return a
	}
	return b
}

func nowUnix() int64 { return time.Now().Unix() }

func fmtTime(unix int64) string { return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04 UTC") }

func avlNew() avl.Tree { return avl.Tree{} }
