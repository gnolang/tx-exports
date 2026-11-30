package pact

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"time"

	"gno.land/p/g1we56w0r20cc9g97tfksunsnlv7u4r7c39dk8e3/streak"
)

const (
	realmPath    = "gno.land/r/g1we56w0r20cc9g97tfksunsnlv7u4r7c39dk8e3/pact"
	minStake     int64 = 1000000
	maxStake     int64 = 1000000000
	minDuration        = 3
	maxDuration        = 90
	maxHabitLen        = 140
	maxNoteLen         = 280
	maxDisputes        = 1
	disputeWindow int64 = 86400
	maxInt64Val   int64 = 9223372036854775807
	minInt64Val   int64 = -9223372036854775808
)

// Status is the lifecycle state of a pact.
type Status uint8

const (
	StatusPending Status = iota
	StatusActive
	StatusCompleted
	StatusFailed
	StatusCancelled
)

func (s Status) String() string {
	switch s {
	case StatusPending:
		return "pending"
	case StatusActive:
		return "active"
	case StatusCompleted:
		return "completed"
	case StatusFailed:
		return "failed"
	case StatusCancelled:
		return "cancelled"
	default:
		return "unknown"
	}
}

// Pact is an on-chain habit pact.
type Pact struct {
	ID           uint64
	Owner        address
	Buddy        address
	Habit        string
	DurationDays int
	Stake        int64
	StartDay     int64
	EndDay       int64
	CreatedDay   int64
	Status       Status
	Tracker      *streak.Tracker
	Notes        map[int64]string
	Disputes     int
}

var (
	pacts          = make(map[uint64]*Pact)
	userPacts      = make(map[address][]uint64)
	counter        uint64
	pool           int64
	totalStaked    int64
	pendingCount   int
	activeCount    int
	completedCount int
	failedCount    int
	cancelledCount int

	pauseOwner address
	pauseFlag  bool
)

func init() {
	pauseOwner = unsafe.PreviousRealm().Address()
}

// SetPaused enables or disables creation of new pacts. Owner only.
func SetPaused(cur realm, paused bool) {
	if cur.Previous().Address() != pauseOwner {
		panic("only owner can pause")
	}
	pauseFlag = paused
}

// Paused returns whether new pact creation is paused.
func Paused() bool {
	return pauseFlag
}

// CreatePact creates a pending pact. The owner must send exactly one ugnot coin
// stake with the transaction. Only direct user-call transactions are accepted.
func CreatePact(cur realm, habit string, days int, buddy address) uint64 {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	if pauseFlag {
		panic("pact creation paused")
	}

	owner := cur.Previous().Address()
	if !buddy.IsValid() {
		panic("invalid buddy address")
	}
	if buddy == owner {
		panic("buddy must be different from owner")
	}
	if habit == "" {
		panic("habit required")
	}
	if len(habit) > maxHabitLen {
		panic("habit too long")
	}
	if days < minDuration || days > maxDuration {
		panic("duration must be between 3 and 90 days")
	}

	sent := unsafe.OriginSend()
	if len(sent) != 1 {
		panic("exactly one coin must be sent")
	}
	if sent[0].Denom != "ugnot" {
		panic("stake must be ugnot")
	}

	stake := sent[0].Amount
	if stake < minStake || stake > maxStake {
		panic("stake must be between 1000000 and 1000000000 ugnot")
	}
	if counter == ^uint64(0) {
		panic("id overflow")
	}

	counter++
	id := counter
	p := &Pact{
		ID:           id,
		Owner:        owner,
		Buddy:        buddy,
		Habit:        habit,
		DurationDays: days,
		Stake:        stake,
		CreatedDay:   currentDay(),
		Status:       StatusPending,
		Notes:        make(map[int64]string),
	}

	pacts[id] = p
	userPacts[owner] = append(userPacts[owner], id)
	userPacts[buddy] = append(userPacts[buddy], id)
	totalStaked = addInt64(totalStaked, stake, "total staked overflow")
	pendingCount++

	return id
}

// AcceptPact activates a pending pact. Only the named buddy may accept.
func AcceptPact(cur realm, id uint64) {
	p := mustPact(id)
	if cur.Previous().Address() != p.Buddy {
		panic("only buddy can accept")
	}
	if p.Status != StatusPending {
		panic("pact not pending")
	}

	now := time.Now().Unix()
	// The pact starts at the next UTC midnight so a late-day accept cannot
	// leave the owner only minutes to check in for day one.
	startDay := streak.DayIndex(now) + 1
	p.Status = StatusActive
	p.StartDay = startDay
	p.EndDay = startDay + int64(p.DurationDays)
	p.Tracker = streak.NewTracker(startDay*86400, 0)

	pendingCount--
	activeCount++
}

// CancelPact cancels a pending pact and refunds the owner in full.
func CancelPact(cur realm, id uint64) {
	p := mustPact(id)
	if cur.Previous().Address() != p.Owner {
		panic("only owner can cancel")
	}
	if p.Status != StatusPending {
		panic("pact not pending")
	}

	p.Status = StatusCancelled
	pendingCount--
	cancelledCount++
	totalStaked = subInt64NonNeg(totalStaked, p.Stake, "total staked underflow")

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	banker_.SendCoins(cur.Address(), p.Owner, chain.Coins{
		chain.NewCoin("ugnot", p.Stake),
	})
}

// CheckIn records the owner's daily check-in. The streak package enforces
// one check-in per day.
func CheckIn(cur realm, id uint64, note string) {
	p := mustPact(id)
	if cur.Previous().Address() != p.Owner {
		panic("only owner can check in")
	}
	if p.Status != StatusActive {
		panic("pact not active")
	}
	if len(note) > maxNoteLen {
		panic("note too long")
	}
	if p.Tracker == nil {
		panic("tracker missing")
	}

	now := time.Now().Unix()
	today := streak.DayIndex(now)
	if today < p.StartDay || today >= p.EndDay {
		panic("outside pact window")
	}
	if err := p.Tracker.CheckIn(now); err != nil {
		panic(err.Error())
	}
	p.Notes[today] = note
}

// Dispute lets the buddy revoke one check-in from today or yesterday.
// Each pact allows at most one dispute, keeping the mechanism simple.
func Dispute(cur realm, id uint64, day int64) {
	p := mustPact(id)
	if cur.Previous().Address() != p.Buddy {
		panic("only buddy can dispute")
	}
	if p.Status != StatusActive {
		panic("pact not active")
	}
	if p.Disputes >= maxDisputes {
		panic("dispute limit reached")
	}
	if p.Tracker == nil {
		panic("tracker missing")
	}

	now := time.Now().Unix()
	today := streak.DayIndex(now)
	if day != today && day != today-1 {
		panic("can only dispute today or yesterday")
	}
	if day < p.StartDay || day >= p.EndDay {
		panic("day outside pact window")
	}

	checkedAt, ok := p.Tracker.CheckedInAt(day)
	if !ok {
		panic("no check-in for day")
	}
	if now > checkedAt && now-checkedAt > disputeWindow {
		panic("dispute window expired")
	}
	if err := p.Tracker.Revoke(day); err != nil {
		panic(err.Error())
	}

	delete(p.Notes, day)
	p.Disputes++
}

// Settle closes an active pact.
//
// If any completed day has no check-in, the pact fails immediately and the
// stake is moved to the community pool. Otherwise the pact may only complete
// after the full duration has passed; the owner receives the stake plus a pool
// bonus and the buddy receives a small pool-funded reward when possible.
func Settle(cur realm, id uint64) {
	p := mustPact(id)
	if p.Status != StatusActive {
		panic("pact not active")
	}
	if p.Tracker == nil {
		panic("tracker missing")
	}
	if pool < 0 || totalStaked < 0 {
		panic("invalid accounting")
	}

	now := time.Now().Unix()
	today := streak.DayIndex(now)
	missed := p.Tracker.MissedSince(p.StartDay, now)
	if len(missed) > 0 {
		p.Status = StatusFailed
		activeCount--
		failedCount++
		totalStaked = subInt64NonNeg(totalStaked, p.Stake, "total staked underflow")
		pool = addInt64(pool, p.Stake, "pool overflow")
		return
	}

	if today < p.EndDay {
		panic("pact not ended")
	}

	p.Status = StatusCompleted
	activeCount--
	completedCount++
	totalStaked = subInt64NonNeg(totalStaked, p.Stake, "total staked underflow")

	ownerBonus := p.Stake / 10
	if ownerBonus > pool {
		ownerBonus = pool
	}
	if ownerBonus < 0 {
		ownerBonus = 0
	}

	remainingPool := pool - ownerBonus
	if p.Stake > maxInt64Val/2 {
		panic("stake overflow")
	}
	buddyReward := p.Stake * 2 / 100
	if buddyReward > remainingPool {
		buddyReward = remainingPool
	}
	if buddyReward < 0 {
		buddyReward = 0
	}

	totalBonus := addInt64(ownerBonus, buddyReward, "bonus overflow")
	if totalBonus > pool {
		panic("pool underflow")
	}
	pool -= totalBonus

	banker_ := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	realmAddr := cur.Address()

	ownerAmount := addInt64(p.Stake, ownerBonus, "owner amount overflow")
	if ownerAmount > 0 {
		banker_.SendCoins(realmAddr, p.Owner, chain.Coins{
			chain.NewCoin("ugnot", ownerAmount),
		})
	}
	if buddyReward > 0 {
		banker_.SendCoins(realmAddr, p.Buddy, chain.Coins{
			chain.NewCoin("ugnot", buddyReward),
		})
	}
}

func currentDay() int64 {
	return streak.DayIndex(time.Now().Unix())
}

func mustPact(id uint64) *Pact {
	p := pacts[id]
	if p == nil {
		panic("unknown pact")
	}
	return p
}

func addInt64(a, b int64, msg string) int64 {
	if b > 0 && a > maxInt64Val-b {
		panic(msg)
	}
	if b < 0 && a < minInt64Val-b {
		panic(msg)
	}
	return a + b
}

func subInt64NonNeg(a, b int64, msg string) int64 {
	if b < 0 || b > a {
		panic(msg)
	}
	return a - b
}
