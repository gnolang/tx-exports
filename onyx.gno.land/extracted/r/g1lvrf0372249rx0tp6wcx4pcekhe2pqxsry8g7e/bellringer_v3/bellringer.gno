// Package bellringer_v3 is the Bell Tower: an on-chain alarm clock for
// Gno.land realms. A realm (or a user) schedules a bell with a GNOT tip;
// when the bell is due, any keeper may call the target realm's action, the
// action calls Ring, and Bellringer pays the tip to the keeper who signed
// that transaction. Open keepers race for tips.
//
// v3 adds repeating bells, an optional bell argument, realm tip credit
// (TopUp), pull-based payment from the scheduling realm, expiry refunds and
// a live dashboard with a keeper leaderboard.
package bellringer_v3

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellhelper"
)

const (
	// MinIntervalSeconds is the shortest gap between rings of a repeating bell.
	MinIntervalSeconds int64 = 60
	// MaxIntervalSeconds is the longest gap between rings of a repeating bell.
	MaxIntervalSeconds int64 = 30 * 24 * 3600
	// DefaultGraceSeconds is how long a due bell waits for a keeper before
	// anyone may call Expire to refund its tip.
	DefaultGraceSeconds int64 = 24 * 3600
	MinGraceSeconds     int64 = 60
	MaxGraceSeconds     int64 = 30 * 24 * 3600
	MaxLabelLen               = 80
	historyLimit              = 50
)

// Bell statuses.
const (
	StatusWaiting   = "Waiting"
	StatusDue       = "Due" // derived: Waiting and past DueAt
	StatusRung      = "Rung"
	StatusCancelled = "Cancelled"
	StatusExpired   = "Expired"
	StatusFinished  = "Finished" // repeating bell whose credit ran out
)

// Bell is one scheduled callback.
type Bell struct {
	ID            string
	Label         string
	DueAt         time.Time
	Target        string
	Action        string
	Arg           string // optional single argument passed by the keeper; "" = none
	Tip           int64  // ugnot paid to the keeper for each ring
	Owner         address
	SchedulerPath string // scheduling realm; "" for a bell scheduled directly by a user
	IntervalSecs  int64  // > 0 for a repeating bell
	GraceSecs     int64  // expiry grace after DueAt, fixed when the bell is created
	Rings         int
	Ringer        address // keeper of the latest ring
	LastRungAt    time.Time
	Status        string
	SettledAt     time.Time
}

// Event is one entry in the Bell Tower's recent history.
type Event struct {
	BellID string
	Label  string
	Kind   string
	Who    address
	Tip    int64
	At     time.Time
}

// KeeperStats is one row of the keeper leaderboard.
type KeeperStats struct {
	Keeper address
	Rings  int
	Earned int64
}

var (
	bells        = map[string]Bell{}
	openIDs      []string // Waiting bells, in creation order
	nextID       = 1
	reservedTips int64 // tips reserved for Waiting bells (one ring each)
	credits      = map[string]int64{}
	creditOrder  []string
	totalCredit  int64
	totalRings   int
	totalPaid    int64
	history      []Event
	keepers      []KeeperStats
	keeperIndex  = map[string]int{}
	graceSeconds = DefaultGraceSeconds
	admin        address
)

func init() {
	admin = unsafe.OriginCaller()
}

// ---------------------------------------------------------------------------
// Scheduling

// Schedule lets a user schedule a one-shot bell directly, attaching the tip
// as GNOT. arg is optional ("" for a no-argument action).
func Schedule(cur realm, label string, dueAt time.Time, target string, action string, arg string) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("Schedule must be called directly by a user")
	}
	tip := bellhelper.Attached()
	if tip <= 0 || !bellhelper.IsExactUgnot(unsafe.OriginSend(), tip) {
		panic("attach a positive GNOT tip (ugnot only) with the call")
	}
	reservedTips += tip
	return createBell(cur, label, dueAt, target, action, arg, tip, unsafe.OriginCaller(), "", 0)
}

// ScheduleIn is Schedule with a relative delay, which is easier in gnoweb forms.
func ScheduleIn(cur realm, label string, dueInSeconds int64, target string, action string, arg string) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("ScheduleIn must be called directly by a user")
	}
	if dueInSeconds < 1 || dueInSeconds > MaxIntervalSeconds {
		panic("delay must be between 1 second and 30 days")
	}
	tip := bellhelper.Attached()
	if tip <= 0 || !bellhelper.IsExactUgnot(unsafe.OriginSend(), tip) {
		panic("attach a positive GNOT tip (ugnot only) with the call")
	}
	reservedTips += tip
	due := time.Now().Add(time.Duration(dueInSeconds) * time.Second)
	return createBell(cur, label, due, target, action, arg, tip, unsafe.OriginCaller(), "", 0)
}

// ScheduleFromRealm schedules a one-shot bell whose target is the calling
// realm itself. The tip is funded in one of two ways:
//
//   - pay != nil: Bellringer pulls exactly `tip` from the calling realm with
//     that banker. Pass banker.NewBanker(banker.BankerTypeOriginSend, cur):
//     it is limited to the GNOT the user attached to this message and
//     cannot be kept, so it grants nothing beyond this call.
//   - pay == nil: the tip is taken from the realm's tip credit (see TopUp
//     and DepositCredit).
//
// GNOT that merely sits in Bellringer's balance can never fund a bell.
// A cancellation or expiry refunds the tip to the scheduling realm.
func ScheduleFromRealm(cur realm, pay banker.Banker, label string, dueAt time.Time, action string, arg string, tip int64) string {
	path := callerRealm(cur)
	fundTip(cur, pay, path, tip)
	return createBell(cur, label, dueAt, path, action, arg, tip, chain.PackageAddress(path), path, 0)
}

// ScheduleRepeatingFromRealm schedules a bell that rings every
// intervalSeconds (at least 60), starting at firstDueAt. The first ring is
// funded like ScheduleFromRealm; every later ring is reserved from the
// realm's tip credit right after the previous ring. When the credit cannot
// cover the next tip the bell finishes. The realm can stop it early with
// CancelFromRealm.
func ScheduleRepeatingFromRealm(cur realm, pay banker.Banker, label string, firstDueAt time.Time, intervalSeconds int64, action string, arg string, tip int64) string {
	if intervalSeconds < MinIntervalSeconds || intervalSeconds > MaxIntervalSeconds {
		panic("interval must be between 60 seconds and 30 days")
	}
	path := callerRealm(cur)
	fundTip(cur, pay, path, tip)
	return createBell(cur, label, firstDueAt, path, action, arg, tip, chain.PackageAddress(path), path, intervalSeconds)
}

// callerRealm returns the package path of the code realm calling Bellringer.
func callerRealm(cur realm) string {
	previous := cur.Previous()
	if !previous.IsCode() || !validTarget(previous.PkgPath()) {
		panic("only a realm may call this function")
	}
	return previous.PkgPath()
}

// fundTip reserves one ring's tip for realm `path`, pulled through `pay`
// or taken from the realm's credit.
func fundTip(cur realm, pay banker.Banker, path string, tip int64) {
	if tip <= 0 {
		panic("tip must be positive")
	}
	if pay != nil {
		pull(cur, pay, chain.PackageAddress(path), tip)
	} else {
		if credits[path] < tip {
			panic("realm tip credit is too low: TopUp this realm or pass a banker to pay the tip")
		}
		addCredit(path, -tip)
	}
	reservedTips += tip
}

// pull moves exactly `amount` ugnot from `from` (the calling realm) into
// Bellringer and verifies that it arrived.
func pull(cur realm, pay banker.Banker, from address, amount int64) {
	if !banker.IsCanonical(pay) {
		panic("pay must be a chain banker created by the calling realm")
	}
	before := ownBalance(cur)
	pay.SendCoins(from, cur.Address(), chain.NewCoins(chain.NewCoin("ugnot", amount)))
	if ownBalance(cur) != before+amount {
		panic("tip transfer did not arrive")
	}
}

func createBell(cur realm, label string, dueAt time.Time, target string, action string, arg string, tip int64, owner address, schedulerPath string, interval int64) string {
	if !validLabel(label) {
		panic("label must be 1-80 characters without | [ ] < > ` or line breaks")
	}
	if !validTarget(target) {
		panic("target must be a realm package path")
	}
	if !validAction(action) {
		panic("action must be an exported identifier")
	}
	if arg != "" && !bellhelper.ValidArg(arg) {
		panic("arg must be 1-64 characters from A-Z a-z 0-9 space . _ : - and not start with space or -")
	}
	if !dueAt.After(time.Now()) {
		panic("dueAt must be in the future")
	}
	id := strconv.Itoa(nextID)
	nextID++
	bells[id] = Bell{
		ID: id, Label: label, DueAt: dueAt, Target: target, Action: action, Arg: arg,
		Tip: tip, Owner: owner, SchedulerPath: schedulerPath, IntervalSecs: interval,
		GraceSecs: graceSeconds, Status: StatusWaiting,
	}
	openIDs = append(openIDs, id)
	assertSolvent(cur)
	chain.Emit("BellScheduled", "bellID", id, "target", target, "action", action,
		"arg", arg, "tip", strconv.FormatInt(tip, 10), "interval", strconv.FormatInt(interval, 10))
	return id
}

// ---------------------------------------------------------------------------
// Tip credit

// TopUp credits a realm's tip credit with the GNOT attached by the user.
// Anyone can top up any realm (for example to keep a tavern's repeating
// bell ringing). Credit can only be spent on that realm's bells or
// withdrawn by that realm; the user cannot take it back.
func TopUp(cur realm, realmPath string) {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("TopUp must be called directly by a user")
	}
	if !validTarget(realmPath) {
		panic("realmPath must be a realm package path")
	}
	amount := bellhelper.Attached()
	if amount <= 0 || !bellhelper.IsExactUgnot(unsafe.OriginSend(), amount) {
		panic("attach a positive amount of GNOT (ugnot only)")
	}
	addCredit(realmPath, amount)
	assertSolvent(cur)
	chain.Emit("CreditTopUp", "realm", realmPath, "from", unsafe.OriginCaller().String(), "amount", strconv.FormatInt(amount, 10))
}

// DepositCredit lets a realm add to its own tip credit by pulling `amount`
// through `pay` (normally its BankerTypeOriginSend banker).
func DepositCredit(cur realm, pay banker.Banker, amount int64) {
	path := callerRealm(cur)
	if amount <= 0 {
		panic("amount must be positive")
	}
	pull(cur, pay, chain.PackageAddress(path), amount)
	addCredit(path, amount)
	assertSolvent(cur)
	chain.Emit("CreditDeposit", "realm", path, "amount", strconv.FormatInt(amount, 10))
}

// WithdrawCredit sends `amount` of the calling realm's credit back to the
// realm's own package address.
func WithdrawCredit(cur realm, amount int64) {
	path := callerRealm(cur)
	if amount <= 0 || credits[path] < amount {
		panic("amount must be positive and within the realm's credit")
	}
	addCredit(path, -amount)
	send(cur, chain.PackageAddress(path), amount)
	chain.Emit("CreditWithdrawn", "realm", path, "amount", strconv.FormatInt(amount, 10))
}

func addCredit(path string, delta int64) {
	if _, ok := credits[path]; !ok {
		creditOrder = append(creditOrder, path)
	}
	credits[path] += delta
	totalCredit += delta
}

// CreditOf returns a realm's unspent tip credit in ugnot.
func CreditOf(realmPath string) int64 {
	return credits[realmPath]
}

// ---------------------------------------------------------------------------
// Ringing, cancelling, expiring

// Ring can only be called by the bell's target realm, at or after DueAt,
// while the bell is Waiting. The signer of the transaction (normally the
// keeper) receives the tip. A repeating bell then reserves its next tip
// from the realm's credit and moves to its next due time, or finishes.
func Ring(cur realm, bellID string) {
	bell := mustBell(bellID)
	previous := cur.Previous()
	now := time.Now()
	if !previous.IsCode() || !canRing(bell, previous.PkgPath(), now) {
		panic("bell is not due, is already settled, or caller is not its target")
	}
	ringer := unsafe.OriginCaller()
	reservedTips -= bell.Tip
	send(cur, ringer, bell.Tip)
	recordKeeper(ringer, bell.Tip)
	totalRings++
	totalPaid += bell.Tip
	bell.Rings++
	bell.Ringer = ringer
	bell.LastRungAt = now
	logEvent(bell, StatusRung, ringer, bell.Tip, now)

	if bell.IntervalSecs > 0 {
		bell.DueAt = nextDue(bell.DueAt, bell.IntervalSecs, now)
		if credits[bell.SchedulerPath] >= bell.Tip {
			addCredit(bell.SchedulerPath, -bell.Tip)
			reservedTips += bell.Tip
		} else {
			bell.Status = StatusFinished
			bell.SettledAt = now
			removeOpen(bell.ID)
			logEvent(bell, StatusFinished, "", 0, now)
		}
	} else {
		bell.Status = StatusRung
		bell.SettledAt = now
		removeOpen(bell.ID)
	}
	bells[bellID] = bell
	chain.Emit("BellRung", "bellID", bellID, "ringer", ringer.String(), "tip", strconv.FormatInt(bell.Tip, 10), "rings", strconv.Itoa(bell.Rings))
}

// nextDue returns the first occurrence after now, skipping missed slots.
func nextDue(due time.Time, interval int64, now time.Time) time.Time {
	step := time.Duration(interval) * time.Second
	next := due.Add(step)
	if !next.After(now) {
		missed := int64(now.Sub(next)/step) + 1
		next = next.Add(time.Duration(missed) * step)
	}
	return next
}

// Cancel is for the user who scheduled a bell directly, before it is due.
func Cancel(cur realm, bellID string) {
	bell := mustBell(bellID)
	if bell.SchedulerPath != "" || !cur.Previous().IsUserCall() || !canCancel(bell, unsafe.OriginCaller(), time.Now()) {
		panic("only the direct scheduler may cancel before the due time")
	}
	settleRefund(cur, bell, StatusCancelled)
}

// CancelFromRealm lets the scheduling realm cancel its bell before it is
// due (for example after an early completion, or to stop a repeating bell).
// The reserved tip goes back to the realm's package address.
func CancelFromRealm(cur realm, bellID string) {
	bell := mustBell(bellID)
	previous := cur.Previous()
	if bell.SchedulerPath == "" || !previous.IsCode() || previous.PkgPath() != bell.SchedulerPath ||
		!canCancelAtTime(bell, time.Now()) {
		panic("only the scheduling realm may cancel before the due time")
	}
	settleRefund(cur, bell, StatusCancelled)
}

// Expire refunds a bell that nobody rang within its grace window after the
// due time. Anyone may call it; the tip goes to the bell's refund address
// (the scheduling realm, or the user who scheduled it directly).
func Expire(cur realm, bellID string) {
	bell := mustBell(bellID)
	if !canExpire(bell, time.Now()) {
		panic("bell is not past its grace window or is already settled")
	}
	settleRefund(cur, bell, StatusExpired)
}

func settleRefund(cur realm, bell Bell, status string) {
	to := refundAddress(bell)
	now := time.Now()
	reservedTips -= bell.Tip
	send(cur, to, bell.Tip)
	bell.Status = status
	bell.SettledAt = now
	bells[bell.ID] = bell
	removeOpen(bell.ID)
	logEvent(bell, status, to, bell.Tip, now)
	chain.Emit("Bell"+status, "bellID", bell.ID, "refundTo", to.String(), "tip", strconv.FormatInt(bell.Tip, 10))
}

// SetExpiryGrace changes the grace window for bells created from now on.
// Only the deployer may call it. Existing bells keep their own window.
func SetExpiryGrace(cur realm, seconds int64) {
	if !cur.Previous().IsUserCall() || unsafe.OriginCaller() != admin {
		panic("only the deployer may change the expiry grace")
	}
	if seconds < MinGraceSeconds || seconds > MaxGraceSeconds {
		panic("grace must be between 60 seconds and 30 days")
	}
	graceSeconds = seconds
	chain.Emit("ExpiryGraceChanged", "seconds", strconv.FormatInt(seconds, 10))
}

// ExpiryGraceSeconds returns the grace window applied to new bells.
func ExpiryGraceSeconds() int64 {
	return graceSeconds
}

// ---------------------------------------------------------------------------
// Policies and helpers

func refundAddress(bell Bell) address {
	if bell.SchedulerPath != "" {
		return chain.PackageAddress(bell.SchedulerPath)
	}
	return bell.Owner
}

func canRing(bell Bell, previousPath string, now time.Time) bool {
	return bell.Status == StatusWaiting && previousPath == bell.Target && !now.Before(bell.DueAt)
}

func canCancelAtTime(bell Bell, now time.Time) bool {
	return bell.Status == StatusWaiting && now.Before(bell.DueAt)
}

func canCancel(bell Bell, caller address, now time.Time) bool {
	return bell.SchedulerPath == "" && canCancelAtTime(bell, now) && caller == bell.Owner
}

func canExpire(bell Bell, now time.Time) bool {
	deadline := bell.DueAt.Add(time.Duration(bell.GraceSecs) * time.Second)
	return bell.Status == StatusWaiting && !now.Before(deadline)
}

func statusAt(bell Bell, now time.Time) string {
	if bell.Status == StatusWaiting && !now.Before(bell.DueAt) {
		return StatusDue
	}
	return bell.Status
}

func validTarget(target string) bool {
	if !strings.HasPrefix(target, "gno.land/r/") || len(target) > 200 {
		return false
	}
	for i := 0; i < len(target); i++ {
		c := target[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '/' || c == '_' || c == '.' || c == '-'
		if !ok {
			return false
		}
	}
	return true
}

func validAction(action string) bool {
	if len(action) == 0 || len(action) > 64 || action[0] < 'A' || action[0] > 'Z' {
		return false
	}
	for i := 0; i < len(action); i++ {
		c := action[i]
		if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_') {
			return false
		}
	}
	return true
}

func validLabel(label string) bool {
	if strings.TrimSpace(label) == "" || len(label) > MaxLabelLen {
		return false
	}
	for i := 0; i < len(label); i++ {
		c := label[i]
		if c < 0x20 || c == 0x7f || c == '|' || c == '[' || c == ']' || c == '<' || c == '>' || c == '`' {
			return false
		}
	}
	return true
}

func mustBell(id string) Bell {
	bell, ok := bells[id]
	if !ok {
		panic("unknown bell")
	}
	return bell
}

func send(cur realm, to address, amount int64) {
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}

func ownBalance(cur realm) int64 {
	return banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
}

// assertSolvent enforces balance >= reserved tips + realm credit. GNOT above
// that is unclaimed (stray transfers) and no function can spend it.
func assertSolvent(cur realm) {
	if ownBalance(cur) < reservedTips+totalCredit {
		panic("Bellringer balance does not cover reserved tips and credit")
	}
}

func removeOpen(id string) {
	for i, open := range openIDs {
		if open == id {
			openIDs = append(openIDs[:i], openIDs[i+1:]...)
			return
		}
	}
}

func recordKeeper(keeper address, tip int64) {
	key := keeper.String()
	i, ok := keeperIndex[key]
	if !ok {
		keepers = append(keepers, KeeperStats{Keeper: keeper})
		i = len(keepers) - 1
		keeperIndex[key] = i
	}
	stats := keepers[i]
	stats.Rings++
	stats.Earned += tip
	keepers[i] = stats
}

func logEvent(bell Bell, kind string, who address, tip int64, at time.Time) {
	history = append(history, Event{BellID: bell.ID, Label: bell.Label, Kind: kind, Who: who, Tip: tip, At: at})
	if len(history) > historyLimit {
		history = history[len(history)-historyLimit:]
	}
}

// ---------------------------------------------------------------------------
// Queries

func GetBell(id string) Bell {
	bell := mustBell(id)
	bell.Status = statusAt(bell, time.Now())
	return bell
}

// DueBells returns up to `limit` (max 100) bells a keeper can ring now.
func DueBells(limit int) []Bell {
	result := []Bell{}
	if limit < 1 {
		return result
	}
	if limit > 100 {
		limit = 100
	}
	now := time.Now()
	for _, id := range openIDs {
		bell := bells[id]
		if bell.Status == StatusWaiting && !now.Before(bell.DueAt) {
			bell.Status = StatusDue
			result = append(result, bell)
			if len(result) >= limit {
				break
			}
		}
	}
	return result
}

// DueBellQueue is the keeper's primitive view. One line per due bell:
// bellID|targetRealmPath|Action for a no-argument action, or
// bellID|targetRealmPath|Action|arg when the bell carries an argument.
func DueBellQueue(limit int) string {
	lines := []string{}
	for _, bell := range DueBells(limit) {
		line := bell.ID + "|" + bell.Target + "|" + bell.Action
		if bell.Arg != "" {
			line += "|" + bell.Arg
		}
		lines = append(lines, line)
	}
	return strings.Join(lines, "\n")
}

// Leaderboard returns keepers sorted by tips earned (then rings).
func Leaderboard() []KeeperStats {
	out := make([]KeeperStats, len(keepers))
	copy(out, keepers)
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && ranksAbove(out[j], out[j-1]); j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

func ranksAbove(a KeeperStats, b KeeperStats) bool {
	if a.Earned != b.Earned {
		return a.Earned > b.Earned
	}
	return a.Rings > b.Rings
}

// Ledger returns Bellringer's balance split: reserved tips, realm credit,
// and unclaimed GNOT that no function can spend.
func Ledger() (balance int64, reserved int64, credit int64, unclaimed int64) {
	balance = banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(selfPath), "ugnot")
	unclaimed = balance - reservedTips - totalCredit
	if unclaimed < 0 {
		unclaimed = 0
	}
	return balance, reservedTips, totalCredit, unclaimed
}

const selfPath = "gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v3"
