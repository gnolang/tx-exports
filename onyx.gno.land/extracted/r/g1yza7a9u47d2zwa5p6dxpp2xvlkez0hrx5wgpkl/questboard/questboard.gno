// Package questboard is a tavern-style bounty board for gno.land.
//
// Anyone can pin a quest to the board and lock a GNOT reward in escrow
// inside this realm. Other patrons can chip in to grow the bounty.
// Adventurers answer a quest by submitting proof of their work (a link,
// a commit, a transaction hash...). The quest giver awards the escrow to
// the adventurer whose work fulfilled the quest, and that adventurer
// gains renown, which is tracked on-chain and shown in the Hall of Heroes.
//
// Escrow rules (enforced by the realm, not by trust):
//   - Rewards are held by the realm address until awarded or refunded.
//   - The quest giver can only withdraw a quest early while nobody has
//     submitted work yet. After the deadline the giver may withdraw it.
//   - If the giver disappears, any backer can trigger a refund to every
//     backer once the deadline plus a grace period has passed.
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
	"gno.land/p/nt/ufmt/v0"
)

const (
	Denom          = "ugnot"
	MinReward      = int64(1_000_000) // 1 GNOT minimum to post a quest
	MinBacking     = int64(100_000)   // 0.1 GNOT minimum to back a quest
	MaxDays        = 90
	GracePeriod    = 30 * 24 * time.Hour
	MaxTitleLen    = 80
	MaxDetailsLen  = 1200
	MaxProofLen    = 300
	MaxTags        = 4
	MaxTagLen      = 16
	MaxSubmissions = 50
	MaxBackers     = 25
)

type Status int

const (
	StatusOpen Status = iota
	StatusCompleted
	StatusWithdrawn
	StatusRefunded
)

func (s Status) String() string {
	switch s {
	case StatusOpen:
		return "open"
	case StatusCompleted:
		return "completed"
	case StatusWithdrawn:
		return "withdrawn"
	case StatusRefunded:
		return "refunded"
	}
	return "unknown"
}

// Backing is one contribution to a quest's escrow.
type Backing struct {
	Backer address
	Amount int64
}

// Submission is an adventurer's claim that they fulfilled the quest.
type Submission struct {
	Hero  address
	Proof string
	At    time.Time
}

// Quest is a bounty pinned to the board.
type Quest struct {
	ID          seqid.ID
	Giver       address
	Title       string
	Details     string
	Tags        []string
	CreatedAt   time.Time
	Deadline    time.Time
	Backings    []Backing
	Submissions []Submission
	Status      Status
	Winner      address
	ClosedAt    time.Time
}

// Reward returns the total escrowed reward in ugnot.
func (q *Quest) Reward() int64 {
	var total int64
	for _, b := range q.Backings {
		total += b.Amount
	}
	return total
}

func (q *Quest) submissionBy(hero address) int {
	for i, s := range q.Submissions {
		if s.Hero == hero {
			return i
		}
	}
	return -1
}

// Hero holds an adventurer's (or quest giver's) on-chain record.
type Hero struct {
	Addr      address
	Completed []seqid.ID // quests won
	Earned    int64      // ugnot earned
	Posted    int        // quests posted
	Funded    int64      // ugnot paid out to others as a giver
}

var (
	ids    seqid.ID
	quests avl.Tree // seqid.ID.String() -> *Quest
	heroes avl.Tree // address string -> *Hero

	inEscrow  int64
	paidOut   int64
	completed int
)

// PostQuest pins a new quest to the board. The reward is the ugnot sent
// with the transaction (use -send). tags is a comma separated list, days
// is how many days adventurers have to answer the quest (1-90).
//
// Only direct calls (gnokey maketx call / a wallet) are accepted, so the
// attached coins really arrive at this realm.
func PostQuest(cur realm, title, details, tags string, days int) int {
	caller := mustUserCall(cur)
	amount := mustSent(MinReward)

	title = cleanLine(title)
	details = strings.TrimSpace(details)
	if title == "" {
		panic("a quest needs a title")
	}
	if len(title) > MaxTitleLen {
		panic("title too long (max " + strconv.Itoa(MaxTitleLen) + " bytes)")
	}
	if len(details) > MaxDetailsLen {
		panic("details too long (max " + strconv.Itoa(MaxDetailsLen) + " bytes)")
	}
	if days < 1 || days > MaxDays {
		panic("days must be between 1 and " + strconv.Itoa(MaxDays))
	}

	now := time.Now()
	q := &Quest{
		ID:        ids.Next(),
		Giver:     caller,
		Title:     title,
		Details:   details,
		Tags:      parseTags(tags),
		CreatedAt: now,
		Deadline:  now.Add(time.Duration(days) * 24 * time.Hour),
		Backings:  []Backing{{Backer: caller, Amount: amount}},
		Status:    StatusOpen,
	}
	quests.Set(q.ID.String(), q)
	inEscrow += amount
	getOrCreateHero(caller).Posted++

	chain.Emit("QuestPosted", "id", q.ID.String(), "giver", caller.String(), "reward", strconv.FormatInt(amount, 10))
	return int(q.ID)
}

// BackQuest adds the ugnot sent with the transaction to an open quest's
// reward. Backers are refunded if the quest is withdrawn or expires.
func BackQuest(cur realm, id int) {
	caller := mustUserCall(cur)
	amount := mustSent(MinBacking)
	q := mustOpen(id)
	if !time.Now().Before(q.Deadline) {
		panic("quest deadline has passed")
	}
	merged := false
	for i := range q.Backings {
		if q.Backings[i].Backer == caller {
			q.Backings[i].Amount += amount
			merged = true
			break
		}
	}
	if !merged {
		if len(q.Backings) >= MaxBackers {
			panic("this quest already has the maximum number of backers")
		}
		q.Backings = append(q.Backings, Backing{Backer: caller, Amount: amount})
	}
	inEscrow += amount
	chain.Emit("QuestBacked", "id", q.ID.String(), "backer", caller.String(), "amount", strconv.FormatInt(amount, 10))
}

// SubmitWork answers a quest with proof of the work done (a URL, commit,
// tx hash, short note). Submitting again replaces your previous proof.
func SubmitWork(cur realm, id int, proof string) {
	caller := cur.Previous().Address()
	q := mustOpen(id)
	if caller == q.Giver {
		panic("quest givers cannot answer their own quest")
	}
	if !time.Now().Before(q.Deadline) {
		panic("quest deadline has passed")
	}
	proof = cleanLine(proof)
	if proof == "" {
		panic("proof is required")
	}
	if len(proof) > MaxProofLen {
		panic("proof too long (max " + strconv.Itoa(MaxProofLen) + " bytes)")
	}
	s := Submission{Hero: caller, Proof: proof, At: time.Now()}
	if i := q.submissionBy(caller); i >= 0 {
		q.Submissions[i] = s
	} else {
		if len(q.Submissions) >= MaxSubmissions {
			panic("this quest has reached the maximum number of submissions")
		}
		q.Submissions = append(q.Submissions, s)
	}
	getOrCreateHero(caller)
	chain.Emit("WorkSubmitted", "id", q.ID.String(), "hero", caller.String())
}

// Award pays the whole escrow to the adventurer who fulfilled the quest.
// Only the quest giver can award, and only to someone who submitted work.
// Awarding is possible even after the deadline, as long as the quest is
// still open.
func Award(cur realm, id int, hero address) {
	caller := cur.Previous().Address()
	q := mustOpen(id)
	if caller != q.Giver {
		panic("only the quest giver can award this quest")
	}
	if q.submissionBy(hero) < 0 {
		panic("that adventurer has not submitted work for this quest")
	}
	reward := q.Reward()
	q.Status = StatusCompleted
	q.Winner = hero
	q.ClosedAt = time.Now()

	h := getOrCreateHero(hero)
	h.Completed = append(h.Completed, q.ID)
	h.Earned += reward
	getOrCreateHero(q.Giver).Funded += reward

	inEscrow -= reward
	paidOut += reward
	completed++

	bk := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bk.SendCoins(cur.Address(), hero, chain.Coins{{Denom, reward}})
	chain.Emit("QuestCompleted", "id", q.ID.String(), "hero", hero.String(), "reward", strconv.FormatInt(reward, 10))
}

// Withdraw lets the quest giver take a quest off the board and refund
// every backer. Before the deadline this is only allowed while nobody
// has submitted work, so adventurers are never rugged mid-quest.
func Withdraw(cur realm, id int) {
	caller := cur.Previous().Address()
	q := mustOpen(id)
	if caller != q.Giver {
		panic("only the quest giver can withdraw this quest")
	}
	if len(q.Submissions) > 0 && time.Now().Before(q.Deadline) {
		panic("work has been submitted: you can award it, or withdraw after the deadline")
	}
	refund(banker.NewBanker(banker.BankerTypeRealmSend, cur), cur.Address(), q, StatusWithdrawn)
}

// Reclaim protects backers from an absent quest giver: once the deadline
// plus a 30 day grace period has passed without an award, any backer can
// trigger a refund of every backing.
func Reclaim(cur realm, id int) {
	caller := cur.Previous().Address()
	q := mustOpen(id)
	isBacker := false
	for _, b := range q.Backings {
		if b.Backer == caller {
			isBacker = true
			break
		}
	}
	if !isBacker {
		panic("only a backer of this quest can reclaim it")
	}
	if time.Now().Before(q.Deadline.Add(GracePeriod)) {
		panic("reclaim opens 30 days after the deadline (" + q.Deadline.Add(GracePeriod).UTC().Format(time.RFC3339) + ")")
	}
	refund(banker.NewBanker(banker.BankerTypeRealmSend, cur), cur.Address(), q, StatusRefunded)
}

func refund(bk banker.Banker, from address, q *Quest, status Status) {
	q.Status = status
	q.ClosedAt = time.Now()
	inEscrow -= q.Reward()
	for _, b := range q.Backings {
		bk.SendCoins(from, b.Backer, chain.Coins{{Denom, b.Amount}})
	}
	chain.Emit("QuestRefunded", "id", q.ID.String(), "status", status.String())
}

// ---- read helpers (usable by other realms) ----

// QuestInfo returns a summary of a quest, for other realms and tools.
func QuestInfo(id int) (title string, giver address, reward int64, status string, deadline time.Time) {
	q := mustGet(id)
	return q.Title, q.Giver, q.Reward(), q.Status.String(), q.Deadline
}

// Renown returns how many quests an address has completed and the title
// that earns them in the tavern.
func Renown(addr address) (int, string) {
	n := 0
	if h := heroes.Get(addr.String()); h != nil {
		n = len(h.(*Hero).Completed)
	}
	return n, RankFor(n)
}

// RankFor maps completed quests to a tavern rank.
func RankFor(n int) string {
	switch {
	case n >= 25:
		return "Legend"
	case n >= 10:
		return "Champion"
	case n >= 5:
		return "Veteran"
	case n >= 3:
		return "Journeyman"
	case n >= 1:
		return "Apprentice"
	}
	return "Wanderer"
}

// ---- internal helpers ----

func mustUserCall(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("rewards must be sent with a direct call (gnokey maketx call or a wallet)")
	}
	return prev.Address()
}

func mustSent(min int64) int64 {
	sent := unsafe.OriginSend()
	var amount int64
	for _, c := range sent {
		if c.Denom != Denom {
			panic("only " + Denom + " is accepted")
		}
		amount += c.Amount
	}
	if amount < min {
		panic(ufmt.Sprintf("send at least %s with this call", fmtGnot(min)))
	}
	return amount
}

func mustGet(id int) *Quest {
	v := quests.Get(seqid.ID(id).String())
	if v == nil {
		panic("quest not found")
	}
	return v.(*Quest)
}

func mustOpen(id int) *Quest {
	q := mustGet(id)
	if q.Status != StatusOpen {
		panic("quest is " + q.Status.String())
	}
	return q
}

func getOrCreateHero(addr address) *Hero {
	if v := heroes.Get(addr.String()); v != nil {
		return v.(*Hero)
	}
	h := &Hero{Addr: addr}
	heroes.Set(addr.String(), h)
	return h
}

func parseTags(raw string) []string {
	out := []string{}
	for _, t := range strings.Split(raw, ",") {
		t = strings.ToLower(strings.TrimSpace(t))
		if t == "" {
			continue
		}
		for _, r := range t {
			if !((r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-') {
				panic("tags may only contain a-z, 0-9 and '-'")
			}
		}
		if len(t) > MaxTagLen {
			panic("tag too long (max " + strconv.Itoa(MaxTagLen) + ")")
		}
		dup := false
		for _, o := range out {
			if o == t {
				dup = true
			}
		}
		if !dup {
			out = append(out, t)
		}
	}
	if len(out) > MaxTags {
		panic("at most " + strconv.Itoa(MaxTags) + " tags")
	}
	return out
}

// cleanLine collapses whitespace and newlines into single spaces.
func cleanLine(s string) string {
	return strings.Join(strings.Fields(s), " ")
}
