package bellringer_v2

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// Bell is one scheduled callback. Owner is the address that funded the tip
// and receives it back on cancellation: the signing user for Schedule, and
// the scheduling realm's own package address for ScheduleFromRealm.
type Bell struct {
	ID            string
	Label         string
	DueAt         time.Time
	Target        string
	Action        string
	Tip           int64
	Owner         address
	SchedulerPath string
	Ringer        address
	Status        string
}

var bells = map[string]Bell{}
var bellOrder []string
var nextID int = 1
var reservedTips int64

// accountedBalance is the part of Bellringer's own ugnot balance that is
// already accounted for: reserved tips plus any surplus absorbed when a bell
// was created (over-payments, earlier stray transfers). createBell sets it to
// the full balance; Ring and refunds subtract exactly the tip they pay out.
// GNOT above accountedBalance is a new, unclaimed deposit, and only that
// can fund ScheduleFromRealm. Invariant: balance >= accountedBalance >= reservedTips.
var accountedBalance int64

func RealmAddress() address {
	return chain.PackageAddress("gno.land/r/g1lvrf0372249rx0tp6wcx4pcekhe2pqxsry8g7e/bellringer_v2")
}

// Schedule accepts a direct user call with its tip attached as GNOT.
func Schedule(cur realm, label string, dueAt time.Time, target string, action string) string {
	runtime.AssertOriginCall()
	if !cur.Previous().IsUserCall() {
		panic("Schedule must be called directly by a user")
	}
	tip := unsafe.OriginSend().AmountOf("ugnot")
	if tip <= 0 {
		panic("attach a positive GNOT tip with the call")
	}
	expected := chain.NewCoins(chain.NewCoin("ugnot", tip)).String()
	if unsafe.OriginSend().String() != expected {
		panic("only GNOT may be attached to Schedule")
	}
	return createBell(cur, label, dueAt, target, action, tip, unsafe.OriginCaller())
}

// ScheduleFromRealm accepts a tip already transferred into this realm by
// the target realm. A realm can schedule only its own target action.
// The tip must be transferred to Bellringer in the same transaction, after
// Bellringer's last state change; pre-existing surplus cannot pay for it.
// A cancellation refunds the tip to the scheduling realm's package address.
func ScheduleFromRealm(cur realm, label string, dueAt time.Time, target string, action string, tip int64) string {
	previous := cur.Previous()
	if !previous.IsCode() || previous.PkgPath() != target {
		panic("only the target realm may schedule its own bell")
	}
	if tip <= 0 {
		panic("tip must be positive")
	}
	balance := ownBalance(cur)
	if newDeposit(balance, accountedBalance) < tip {
		panic("transfer the tip to Bellringer in this transaction before calling ScheduleFromRealm")
	}
	if balance < reservedTips+tip {
		panic("Bellringer balance does not cover all reserved tips")
	}
	return createBell(cur, label, dueAt, target, action, tip, chain.PackageAddress(previous.PkgPath()))
}

// newDeposit is the GNOT that reached Bellringer since its last state change.
func newDeposit(balance int64, accounted int64) int64 {
	if balance <= accounted {
		return 0
	}
	return balance - accounted
}

func ownBalance(cur realm) int64 {
	return banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
}

// syncBalance absorbs the whole current balance after a bell is created, so
// the next ScheduleFromRealm can only claim GNOT that arrives after this point.
func syncBalance(cur realm) {
	accountedBalance = ownBalance(cur)
}

func createBell(cur realm, label string, dueAt time.Time, target string, action string, tip int64, owner address) string {
	if strings.TrimSpace(label) == "" {
		panic("label is required")
	}
	if !validTarget(target) {
		panic("target must be a realm package path")
	}
	if !validAction(action) {
		panic("action must be a public identifier")
	}
	if !dueAt.After(time.Now()) {
		panic("dueAt must be in the future")
	}
	id := strconv.Itoa(nextID)
	nextID++
	bell := Bell{
		ID: id, Label: label, DueAt: dueAt, Target: target,
		Action: action, Tip: tip, Owner: owner,
		SchedulerPath: cur.Previous().PkgPath(), Status: "Waiting",
	}
	bells[id] = bell
	bellOrder = append(bellOrder, id)
	reservedTips += tip
	syncBalance(cur)
	chain.Emit("BellScheduled", "bellID", id, "target", target, "action", action, "tip", strconv.FormatInt(tip, 10))
	return id
}

func validTarget(target string) bool {
	return strings.HasPrefix(target, "gno.land/r/") &&
		!strings.Contains(target, "|") &&
		!strings.Contains(target, "\n") &&
		!strings.Contains(target, " ")
}

func validAction(action string) bool {
	if len(action) == 0 {
		return false
	}
	for i := 0; i < len(action); i++ {
		c := action[i]
		if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_') {
			return false
		}
	}
	return action[0] >= 'A' && action[0] <= 'Z'
}

// Ring can only be called by the exact target realm, at or after dueAt,
// and exactly once. The original signer of the target-action transaction
// (normally the keeper wallet) receives the reserved tip.
func Ring(cur realm, bellID string) {
	bell, ok := bells[bellID]
	if !ok {
		panic("unknown bell")
	}
	previous := cur.Previous()
	if !previous.IsCode() || !canRing(bell, previous.PkgPath(), time.Now()) {
		panic("bell is not due, is already settled, or caller is not its target")
	}
	ringer := unsafe.OriginCaller()
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), ringer, chain.NewCoins(chain.NewCoin("ugnot", bell.Tip)))
	bell.Status = "Rung"
	bell.Ringer = ringer
	bells[bellID] = bell
	reservedTips -= bell.Tip
	accountedBalance -= bell.Tip
	chain.Emit("BellRung", "bellID", bellID, "ringer", ringer.String(), "tip", strconv.FormatInt(bell.Tip, 10))
}

// Cancel is for the original user who scheduled a bell directly.
func Cancel(cur realm, bellID string) {
	bell, ok := bells[bellID]
	if !ok {
		panic("unknown bell")
	}
	if bell.SchedulerPath != "" || !cur.Previous().IsUserCall() || !canCancel(bell, unsafe.OriginCaller(), time.Now()) {
		panic("only the direct scheduler may cancel before the due time")
	}
	refundBell(cur, bell)
}

// CancelFromRealm lets a scheduling realm cancel after its own early completion.
func CancelFromRealm(cur realm, bellID string) {
	bell, ok := bells[bellID]
	if !ok {
		panic("unknown bell")
	}
	previous := cur.Previous()
	if bell.SchedulerPath == "" || previous.PkgPath() != bell.SchedulerPath ||
		!previous.IsCode() || !canCancelAtTime(bell, time.Now()) {
		panic("only the scheduling realm may cancel before the due time")
	}
	refundBell(cur, bell)
}

func refundBell(cur realm, bell Bell) {
	to := refundAddress(bell)
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	bank.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", bell.Tip)))
	bell.Status = "Cancelled"
	bells[bell.ID] = bell
	reservedTips -= bell.Tip
	accountedBalance -= bell.Tip
	chain.Emit("BellCancelled", "bellID", bell.ID, "owner", to.String(), "tip", strconv.FormatInt(bell.Tip, 10))
}

// refundAddress returns who funded the tip: the scheduling realm for
// realm-scheduled bells, otherwise the user who called Schedule.
func refundAddress(bell Bell) address {
	if bell.SchedulerPath != "" {
		return chain.PackageAddress(bell.SchedulerPath)
	}
	return bell.Owner
}

func canRing(bell Bell, previousPath string, now time.Time) bool {
	return bell.Status == "Waiting" && previousPath == bell.Target && !now.Before(bell.DueAt)
}

func canCancelAtTime(bell Bell, now time.Time) bool {
	return bell.Status == "Waiting" && now.Before(bell.DueAt)
}

func canCancel(bell Bell, caller address, now time.Time) bool {
	return bell.SchedulerPath == "" && canCancelAtTime(bell, now) && caller == bell.Owner
}

func statusAt(bell Bell, now time.Time) string {
	if bell.Status != "Waiting" {
		return bell.Status
	}
	if !now.Before(bell.DueAt) {
		return "Due"
	}
	return "Waiting"
}

func GetBell(id string) Bell {
	bell, ok := bells[id]
	if !ok {
		panic("unknown bell")
	}
	bell.Status = statusAt(bell, time.Now())
	return bell
}

func DueBells(limit int) []Bell {
	if limit < 1 {
		return []Bell{}
	}
	if limit > 100 {
		limit = 100
	}
	now := time.Now()
	result := []Bell{}
	for _, id := range bellOrder {
		bell := bells[id]
		if bell.Status == "Waiting" && !now.Before(bell.DueAt) {
			bell.Status = "Due"
			result = append(result, bell)
			if len(result) >= limit {
				break
			}
		}
	}
	return result
}

// DueBellQueue is a primitive-only view for keeper clients. Each line is
// bellID|targetRealmPath|publicNoArgumentAction.
func DueBellQueue(limit int) string {
	due := DueBells(limit)
	lines := []string{}
	for _, bell := range due {
		lines = append(lines, bell.ID+"|"+bell.Target+"|"+bell.Action)
	}
	return strings.Join(lines, "\n")
}

func Render(path string) string {
	now := time.Now()
	out := "# Bell Tower\n\nBellringer pays the first eligible keeper who triggers a scheduled target action. Tips are held in this realm until a successful ring or cancellation.\n\n"
	out += "| Bell | Target / action | Due | Status | Tip (ugnot) | Ringer |\n"
	out += "|---|---|---|---|---:|---|\n"
	for _, id := range bellOrder {
		bell := bells[id]
		ringer := "—"
		if bell.Ringer != "" {
			ringer = bell.Ringer.String()
		}
		out += "| " + bell.ID + ": " + bell.Label + " | " + bell.Target + " / " + bell.Action +
			" | " + bell.DueAt.String() + " | " + statusAt(bell, now) +
			" | " + strconv.FormatInt(bell.Tip, 10) + " | " + ringer + " |\n"
	}
	if len(bellOrder) == 0 {
		out += "| — | — | — | Waiting for the first bell | — | — |\n"
	}
	out += "\n## How to use\n\n1. Send a GNOT tip with Schedule, or transfer a tip from your realm and call ScheduleFromRealm.\n"
	out += "2. Persist the returned bell ID and set target to your realm path plus its public no-argument action.\n"
	out += "3. In that action, call Ring(cross(cur), bellID); an early completion may call CancelFromRealm instead.\n\n"
	out += "Example: call Schedule(cur, label, dueAt, target, action) with an attached GNOT tip; then call Ring(cross(cur), bellID) from your target action.\n"
	out += "\nReserved tips: " + strconv.FormatInt(reservedTips, 10) + " ugnot."
	return out
}
