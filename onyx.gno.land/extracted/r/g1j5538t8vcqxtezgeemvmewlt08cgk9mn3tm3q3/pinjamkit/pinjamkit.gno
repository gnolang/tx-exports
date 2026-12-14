// Package pinjamkit is PinjamKit: a peer-to-peer equipment lending library
// for Gno.land.
//
// A community member lists a physical tool (a drill, a projector, a tent)
// with a refundable deposit and a daily fee, both in ugnot. A borrower locks
// deposit + fee in this realm, takes the tool off-chain, and marks the return
// with a hash of the return-condition evidence (for example the SHA-256 of a
// photo set). The owner then confirms the return clean, or claims damage up
// to the deposit. A damage claim is settled by the borrower accepting it, or
// by a neutral inspector named at listing time. Late returns deduct a per-day
// late fee from the deposit. An item that is never returned can be forfeited
// to the owner after the due date plus a grace period.
//
// The realm never judges the physical world: condition hashes, the inspector,
// and the parties' own confirmation are the evidence layer. What the realm
// guarantees is the money: every ugnot it holds is accounted as exactly one
// active loan's deposit + prepaid fee, deductions are capped at the deposit,
// and settlement always pays out deposit + fee in full, split between owner
// and borrower. HeldUgnot() exposes that liability so anyone can audit it
// against the realm's bank balance.
//
// Payment safety: Borrow is the only payable entry point. It requires a
// direct user call (cur.Previous().IsUserCall()) before reading
// unsafe.OriginSend(), so the coins checked are the coins that actually
// landed at this realm. The envelope must be exactly one ugnot coin equal to
// deposit + fee; under- and overpayment are rejected, never partially kept.
// Non-payable entry points reject attached coins so nothing can be stranded.
package pinjamkit

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// Denom is the only coin this realm accepts: native ugnot.
const Denom = "ugnot"

const (
	// Status values for an item.
	StatusAvailable = "available"
	StatusBorrowed  = "borrowed"
	StatusReturned  = "returned" // back with the owner, awaiting confirmation
	StatusDisputed  = "disputed" // damage claimed, awaiting borrower/inspector
	StatusRetired   = "retired"
	StatusLost      = "lost" // forfeited after overdue + grace

	secondsPerDay = int64(86400)
	// GraceSeconds is how long after the due time a borrower may still
	// return the item before the owner can forfeit the deposit.
	GraceSeconds = int64(7 * 86400)

	maxNameRunes     = 80
	maxCategoryRunes = 40
	maxDaysCap       = 90
	// Amount caps keep fee arithmetic far from int64 overflow:
	// fee <= dailyFee * 90 <= 9e15, deposit + fee <= ~1.1e16.
	maxDeposit  = int64(10000000000000000) // 1e16 ugnot
	maxDailyFee = int64(100000000000000)   // 1e14 ugnot
)

// Item is one lendable tool and, while a loan is active, that loan's terms.
type Item struct {
	ID            int
	Owner         address
	Inspector     address
	Name          string
	Category      string
	ConditionHash string // sha256 hex of the listing-condition evidence
	Deposit       int64  // ugnot, refundable
	DailyFee      int64  // ugnot per day, also the late fee per started day
	MaxDays       int
	Status        string
	LoanCount     int

	// Active loan (zero when Status is available/retired).
	Borrower     address
	StartUnix    int64
	DueUnix      int64
	ReturnUnix   int64
	ReturnHash   string // sha256 hex of the return-condition evidence
	FeePaid      int64  // prepaid rental fee held for this loan
	DamageClaim  int64  // owner's claimed damage, while disputed
	LastSettled  string // human summary of the most recent settlement
	TotalEarned  int64  // lifetime ugnot paid to the owner for this item
	TotalRefunds int64  // lifetime ugnot refunded to borrowers
}

// History is one address's lending track record, readable by other realms.
type History struct {
	Borrows      int
	Completed    int
	LateReturns  int
	TotalLateDay int64
	DamageCases  int
	LostItems    int
	LentOut      int
}

var (
	items     []*Item // index i holds the item with ID i+1
	heldUgnot int64   // sum of deposit+fee over all active loans
	histories = map[address]*History{}
)

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func caller(cur realm) address {
	if !cur.IsCurrent() {
		panic("pinjamkit: invalid realm capability")
	}
	return cur.Previous().Address()
}

func mustNoCoins() {
	if len(unsafe.OriginSend()) != 0 {
		panic("pinjamkit: this call takes no coins; do not attach -send")
	}
}

func getItem(id int) *Item {
	if id < 1 || id > len(items) {
		panic("pinjamkit: no such item")
	}
	return items[id-1]
}

func historyOf(addr address) *History {
	h, ok := histories[addr]
	if !ok {
		h = &History{}
		histories[addr] = h
	}
	return h
}

func validHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	for i := 0; i < len(h); i++ {
		c := h[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')) {
			return false
		}
	}
	return true
}

func validateTerms(deposit, dailyFee int64, maxDays int) {
	if deposit <= 0 || deposit > maxDeposit {
		panic("pinjamkit: deposit out of range")
	}
	if dailyFee < 0 || dailyFee > maxDailyFee {
		panic("pinjamkit: daily fee out of range")
	}
	if maxDays < 1 || maxDays > maxDaysCap {
		panic("pinjamkit: maxDays must be 1..90")
	}
}

// lateDays counts started days past the due time at return time.
func lateDays(dueUnix, returnUnix int64) int64 {
	if returnUnix <= dueUnix {
		return 0
	}
	return (returnUnix - dueUnix + secondsPerDay - 1) / secondsPerDay
}

// settle closes the active loan on it with the given damage amount (already
// validated <= deposit). It pays the owner fee + deductions and refunds the
// borrower the rest of the deposit, so owner + borrower == deposit + fee.
func settle(cur realm, it *Item, damage int64) {
	late := lateDays(it.DueUnix, it.ReturnUnix)
	deduction := damage + late*it.DailyFee
	if deduction > it.Deposit {
		deduction = it.Deposit
	}
	ownerPay := it.FeePaid + deduction
	refund := it.Deposit - deduction

	borrower := it.Borrower
	owner := it.Owner
	heldUgnot -= it.Deposit + it.FeePaid
	it.TotalEarned += ownerPay
	it.TotalRefunds += refund
	it.LastSettled = "damage " + strconv.FormatInt(damage, 10) +
		" ugnot, late " + strconv.FormatInt(late, 10) + " day(s), owner paid " +
		strconv.FormatInt(ownerPay, 10) + " ugnot, borrower refunded " +
		strconv.FormatInt(refund, 10) + " ugnot"

	h := historyOf(borrower)
	h.Completed++
	if late > 0 {
		h.LateReturns++
		h.TotalLateDay += late
	}
	if damage > 0 {
		h.DamageCases++
	}

	// Clear the loan before moving coins (checks-effects-interactions).
	it.Status = StatusAvailable
	it.Borrower = ""
	it.StartUnix = 0
	it.DueUnix = 0
	it.ReturnUnix = 0
	it.ReturnHash = ""
	it.FeePaid = 0
	it.DamageClaim = 0

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if ownerPay > 0 {
		b.SendCoins(cur.Address(), owner, chain.NewCoins(chain.NewCoin(Denom, ownerPay)))
	}
	if refund > 0 {
		b.SendCoins(cur.Address(), borrower, chain.NewCoins(chain.NewCoin(Denom, refund)))
	}
	chain.Emit("LoanSettled",
		"item", strconv.Itoa(it.ID),
		"owner", owner.String(),
		"borrower", borrower.String(),
		"damage", strconv.FormatInt(damage, 10),
		"lateDays", strconv.FormatInt(late, 10),
		"ownerPay", strconv.FormatInt(ownerPay, 10),
		"refund", strconv.FormatInt(refund, 10),
	)
}

// ---------------------------------------------------------------------------
// Crossing functions
// ---------------------------------------------------------------------------

// RegisterItem lists a new tool. The caller is the owner. inspector is a
// neutral address that resolves damage disputes; it must differ from the
// owner, and the inspector cannot borrow this item (that would make them
// judge in their own case). conditionHash is the sha256 hex of the
// listing-condition evidence. Returns the new item ID.
func RegisterItem(cur realm, name, category, conditionHash string, deposit, dailyFee int64, maxDays int, inspector address) int {
	owner := caller(cur)
	mustNoCoins()
	name = strings.TrimSpace(name)
	category = strings.TrimSpace(category)
	if utf8.RuneCountInString(name) < 3 || utf8.RuneCountInString(name) > maxNameRunes {
		panic("pinjamkit: name must be 3..80 characters")
	}
	if utf8.RuneCountInString(category) < 2 || utf8.RuneCountInString(category) > maxCategoryRunes {
		panic("pinjamkit: category must be 2..40 characters")
	}
	if !validHash(conditionHash) {
		panic("pinjamkit: conditionHash must be 64 hex characters (sha256)")
	}
	validateTerms(deposit, dailyFee, maxDays)
	if !inspector.IsValid() || inspector == owner {
		panic("pinjamkit: inspector must be a valid address different from the owner")
	}
	it := &Item{
		ID:            len(items) + 1,
		Owner:         owner,
		Inspector:     inspector,
		Name:          name,
		Category:      category,
		ConditionHash: strings.ToLower(conditionHash),
		Deposit:       deposit,
		DailyFee:      dailyFee,
		MaxDays:       maxDays,
		Status:        StatusAvailable,
	}
	items = append(items, it)
	chain.Emit("ItemRegistered",
		"item", strconv.Itoa(it.ID),
		"owner", owner.String(),
		"inspector", inspector.String(),
		"deposit", strconv.FormatInt(deposit, 10),
		"dailyFee", strconv.FormatInt(dailyFee, 10),
	)
	return it.ID
}

// UpdateTerms changes deposit/fee/maxDays/inspector while the item is
// available. Owner only; terms of an active loan never change.
func UpdateTerms(cur realm, id int, deposit, dailyFee int64, maxDays int, inspector address) {
	owner := caller(cur)
	mustNoCoins()
	it := getItem(id)
	if it.Owner != owner {
		panic("pinjamkit: only the owner can update terms")
	}
	if it.Status != StatusAvailable {
		panic("pinjamkit: terms can only change while the item is available")
	}
	validateTerms(deposit, dailyFee, maxDays)
	if !inspector.IsValid() || inspector == owner {
		panic("pinjamkit: inspector must be a valid address different from the owner")
	}
	it.Deposit = deposit
	it.DailyFee = dailyFee
	it.MaxDays = maxDays
	it.Inspector = inspector
	chain.Emit("TermsUpdated", "item", strconv.Itoa(id), "owner", owner.String())
}

// RetireItem removes an available item from lending. Owner only.
func RetireItem(cur realm, id int) {
	owner := caller(cur)
	mustNoCoins()
	it := getItem(id)
	if it.Owner != owner {
		panic("pinjamkit: only the owner can retire the item")
	}
	if it.Status != StatusAvailable {
		panic("pinjamkit: only an available item can be retired")
	}
	it.Status = StatusRetired
	chain.Emit("ItemRetired", "item", strconv.Itoa(id), "owner", owner.String())
}

// Borrow locks deposit + days*dailyFee and starts a loan. Payable: attach
// exactly that total as a single ugnot coin with -send, from a direct user
// call. Returns the due time (unix seconds).
func Borrow(cur realm, id int, days int) int64 {
	if !cur.IsCurrent() {
		panic("pinjamkit: invalid realm capability")
	}
	if !cur.Previous().IsUserCall() {
		panic("pinjamkit: Borrow must be a direct user call")
	}
	borrower := cur.Previous().Address()
	it := getItem(id)
	if it.Status != StatusAvailable {
		panic("pinjamkit: item is not available")
	}
	if borrower == it.Owner {
		panic("pinjamkit: the owner cannot borrow their own item")
	}
	if borrower == it.Inspector {
		panic("pinjamkit: the inspector cannot borrow this item")
	}
	if days < 1 || days > it.MaxDays {
		panic("pinjamkit: days must be 1..maxDays")
	}
	fee := it.DailyFee * int64(days)
	total := it.Deposit + fee
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != Denom || coins[0].Amount != total {
		panic("pinjamkit: attach exactly deposit+fee as one ugnot coin; use Quote(id, days)")
	}
	now := time.Now().Unix()
	it.Status = StatusBorrowed
	it.Borrower = borrower
	it.StartUnix = now
	it.DueUnix = now + int64(days)*secondsPerDay
	it.ReturnUnix = 0
	it.ReturnHash = ""
	it.FeePaid = fee
	it.DamageClaim = 0
	it.LoanCount++
	heldUgnot += total
	historyOf(borrower).Borrows++
	historyOf(it.Owner).LentOut++
	chain.Emit("ItemBorrowed",
		"item", strconv.Itoa(id),
		"borrower", borrower.String(),
		"days", strconv.Itoa(days),
		"deposit", strconv.FormatInt(it.Deposit, 10),
		"fee", strconv.FormatInt(fee, 10),
		"dueUnix", strconv.FormatInt(it.DueUnix, 10),
	)
	return it.DueUnix
}

// MarkReturned records that the borrower physically returned the item, with
// the sha256 hex of the return-condition evidence. Borrower only. The late
// fee clock stops here, not when the owner confirms.
func MarkReturned(cur realm, id int, returnHash string) {
	borrower := caller(cur)
	mustNoCoins()
	it := getItem(id)
	if it.Status != StatusBorrowed {
		panic("pinjamkit: item is not on loan")
	}
	if it.Borrower != borrower {
		panic("pinjamkit: only the borrower can mark the return")
	}
	if !validHash(returnHash) {
		panic("pinjamkit: returnHash must be 64 hex characters (sha256)")
	}
	it.Status = StatusReturned
	it.ReturnUnix = time.Now().Unix()
	it.ReturnHash = strings.ToLower(returnHash)
	chain.Emit("ItemReturned",
		"item", strconv.Itoa(id),
		"borrower", borrower.String(),
		"lateDays", strconv.FormatInt(lateDays(it.DueUnix, it.ReturnUnix), 10),
	)
}

// ConfirmReturn is the owner's inspection verdict. damageClaim == 0 settles
// immediately (minus any late fee). damageClaim > 0 opens a dispute: the
// borrower can AcceptDamage, or the inspector ResolveDamage with an amount
// up to the claim. Owner only, after MarkReturned.
func ConfirmReturn(cur realm, id int, damageClaim int64) {
	owner := caller(cur)
	mustNoCoins()
	it := getItem(id)
	if it.Owner != owner {
		panic("pinjamkit: only the owner can confirm the return")
	}
	if it.Status != StatusReturned {
		panic("pinjamkit: item has not been marked returned")
	}
	if damageClaim < 0 || damageClaim > it.Deposit {
		panic("pinjamkit: damage claim must be 0..deposit")
	}
	if damageClaim == 0 {
		settle(cur, it, 0)
		return
	}
	it.Status = StatusDisputed
	it.DamageClaim = damageClaim
	chain.Emit("DamageClaimed",
		"item", strconv.Itoa(id),
		"owner", owner.String(),
		"borrower", it.Borrower.String(),
		"claim", strconv.FormatInt(damageClaim, 10),
	)
}

// AcceptDamage settles a dispute at the owner's claimed amount. Borrower only.
func AcceptDamage(cur realm, id int) {
	borrower := caller(cur)
	mustNoCoins()
	it := getItem(id)
	if it.Status != StatusDisputed {
		panic("pinjamkit: no open damage dispute on this item")
	}
	if it.Borrower != borrower {
		panic("pinjamkit: only the borrower can accept the damage claim")
	}
	settle(cur, it, it.DamageClaim)
}

// ResolveDamage settles a dispute at the inspector's assessed amount, which
// may be anywhere from 0 to the owner's claim. Inspector only.
func ResolveDamage(cur realm, id int, damage int64) {
	inspector := caller(cur)
	mustNoCoins()
	it := getItem(id)
	if it.Status != StatusDisputed {
		panic("pinjamkit: no open damage dispute on this item")
	}
	if it.Inspector != inspector {
		panic("pinjamkit: only the item's inspector can resolve the dispute")
	}
	if damage < 0 || damage > it.DamageClaim {
		panic("pinjamkit: assessed damage must be 0..claim")
	}
	settle(cur, it, damage)
}

// ForfeitOverdue pays the owner the full deposit + fee when the borrower
// never returned the item by due time + grace. Owner only. The item is
// marked lost and can never be lent again.
func ForfeitOverdue(cur realm, id int) {
	owner := caller(cur)
	mustNoCoins()
	it := getItem(id)
	if it.Owner != owner {
		panic("pinjamkit: only the owner can forfeit an overdue loan")
	}
	if it.Status != StatusBorrowed {
		panic("pinjamkit: item is not on an unreturned loan")
	}
	if time.Now().Unix() <= it.DueUnix+GraceSeconds {
		panic("pinjamkit: grace period has not passed yet")
	}
	pay := it.Deposit + it.FeePaid
	borrower := it.Borrower
	heldUgnot -= pay
	it.TotalEarned += pay
	it.LastSettled = "lost: deposit+fee " + strconv.FormatInt(pay, 10) + " ugnot forfeited to owner"
	it.Status = StatusLost
	it.Borrower = ""
	it.FeePaid = 0
	h := historyOf(borrower)
	h.LostItems++
	h.LateReturns++
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), owner, chain.NewCoins(chain.NewCoin(Denom, pay)))
	chain.Emit("LoanForfeited",
		"item", strconv.Itoa(id),
		"owner", owner.String(),
		"borrower", borrower.String(),
		"paid", strconv.FormatInt(pay, 10),
	)
}

// ---------------------------------------------------------------------------
// Queries (read-only; other realms can call these without crossing)
// ---------------------------------------------------------------------------

// ItemCount returns how many items have ever been registered.
func ItemCount() int { return len(items) }

// HeldUgnot returns the realm's total liability: deposit+fee summed over
// active loans. It should equal the realm's ugnot bank balance unless
// someone sent coins to the realm address outside Borrow.
func HeldUgnot() int64 { return heldUgnot }

// IsAvailable reports whether the item can be borrowed right now.
func IsAvailable(id int) bool {
	if id < 1 || id > len(items) {
		return false
	}
	return items[id-1].Status == StatusAvailable
}

// Quote returns (total to attach, deposit, fee) for borrowing id for days.
func Quote(id int, days int) (int64, int64, int64) {
	it := getItem(id)
	if days < 1 || days > it.MaxDays {
		panic("pinjamkit: days must be 1..maxDays")
	}
	fee := it.DailyFee * int64(days)
	return it.Deposit + fee, it.Deposit, fee
}

// ItemSummary is a one-line machine-readable summary of an item.
func ItemSummary(id int) string {
	it := getItem(id)
	return "id=" + strconv.Itoa(it.ID) +
		" status=" + it.Status +
		" owner=" + it.Owner.String() +
		" inspector=" + it.Inspector.String() +
		" deposit=" + strconv.FormatInt(it.Deposit, 10) +
		" dailyFee=" + strconv.FormatInt(it.DailyFee, 10) +
		" maxDays=" + strconv.Itoa(it.MaxDays) +
		" loans=" + strconv.Itoa(it.LoanCount) +
		" borrower=" + it.Borrower.String() +
		" dueUnix=" + strconv.FormatInt(it.DueUnix, 10)
}

// HistoryOf returns an address's lending track record:
// borrows, completed, lateReturns, totalLateDays, damageCases, lostItems,
// lentOut. Unknown addresses read as all zeros.
func HistoryOf(addr address) (int, int, int, int64, int, int, int) {
	h, ok := histories[addr]
	if !ok {
		return 0, 0, 0, 0, 0, 0, 0
	}
	return h.Borrows, h.Completed, h.LateReturns, h.TotalLateDay, h.DamageCases, h.LostItems, h.LentOut
}

// ---------------------------------------------------------------------------
// Render (gnoweb)
// ---------------------------------------------------------------------------

func escapeMD(s string) string {
	r := strings.NewReplacer("\\", "\\\\", "`", "\\`", "*", "\\*", "_", "\\_",
		"[", "\\[", "]", "\\]", "<", "\\<", ">", "\\>", "|", "\\|", "#", "\\#")
	return r.Replace(s)
}

func gnot(ugnot int64) string {
	whole := ugnot / 1000000
	frac := ugnot % 1000000
	if frac == 0 {
		return strconv.FormatInt(whole, 10) + " GNOT"
	}
	fs := strconv.FormatInt(frac+1000000, 10)[1:]
	fs = strings.TrimRight(fs, "0")
	return strconv.FormatInt(whole, 10) + "." + fs + " GNOT"
}

func renderItem(it *Item) string {
	var b strings.Builder
	b.WriteString("## #" + strconv.Itoa(it.ID) + " " + escapeMD(it.Name) + "\n\n")
	b.WriteString("- Category: " + escapeMD(it.Category) + "\n")
	b.WriteString("- Status: **" + it.Status + "**\n")
	b.WriteString("- Owner: `" + it.Owner.String() + "`\n")
	b.WriteString("- Inspector: `" + it.Inspector.String() + "`\n")
	b.WriteString("- Deposit: " + gnot(it.Deposit) + " (" + strconv.FormatInt(it.Deposit, 10) + " ugnot)\n")
	b.WriteString("- Daily fee: " + gnot(it.DailyFee) + " (" + strconv.FormatInt(it.DailyFee, 10) + " ugnot), max " + strconv.Itoa(it.MaxDays) + " days\n")
	b.WriteString("- Condition evidence (sha256): `" + it.ConditionHash + "`\n")
	b.WriteString("- Loans so far: " + strconv.Itoa(it.LoanCount) + "\n")
	if it.Status == StatusBorrowed || it.Status == StatusReturned || it.Status == StatusDisputed {
		b.WriteString("- Borrower: `" + it.Borrower.String() + "`\n")
		b.WriteString("- Due (unix): " + strconv.FormatInt(it.DueUnix, 10) + "\n")
	}
	if it.Status == StatusDisputed {
		b.WriteString("- Damage claim: " + gnot(it.DamageClaim) + " awaiting borrower acceptance or inspector resolution\n")
	}
	if it.LastSettled != "" {
		b.WriteString("- Last settlement: " + escapeMD(it.LastSettled) + "\n")
	}
	b.WriteString("\n")
	return b.String()
}

// Render serves the gnoweb pages: "" lists every item, "item/<id>" shows one.
func Render(path string) string {
	if strings.HasPrefix(path, "item/") {
		id, err := strconv.Atoi(strings.TrimPrefix(path, "item/"))
		if err != nil || id < 1 || id > len(items) {
			return "# PinjamKit\n\nNo such item.\n"
		}
		return "# PinjamKit\n\n" + renderItem(items[id-1])
	}
	var b strings.Builder
	b.WriteString("# PinjamKit — community tool lending on Gno.land\n\n")
	b.WriteString("List a tool with a refundable deposit and a daily fee. Borrowers lock ")
	b.WriteString("deposit + fee in this realm, return the tool with condition evidence, ")
	b.WriteString("and the realm settles: clean return refunds the deposit, late days and ")
	b.WriteString("inspector-assessed damage deduct from it, and a tool never returned ")
	b.WriteString("forfeits the deposit to the owner after a 7-day grace period.\n\n")
	b.WriteString("Items registered: " + strconv.Itoa(len(items)) +
		" · currently held for active loans: " + gnot(heldUgnot) + "\n\n")
	if len(items) == 0 {
		b.WriteString("No tools listed yet. Register the first one with `RegisterItem`.\n")
	}
	for _, it := range items {
		b.WriteString(renderItem(it))
	}
	b.WriteString("---\nBorrow with `Borrow(id, days)` attaching exactly `Quote(id, days)` ugnot. ")
	b.WriteString("Amounts are ugnot (1 GNOT = 1,000,000 ugnot).\n")
	return b.String()
}
