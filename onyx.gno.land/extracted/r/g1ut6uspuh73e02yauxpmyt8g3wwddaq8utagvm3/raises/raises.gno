// Realm raises lets many people fund an application together. The developer locks it here, names a goal, and says beforehand how the money is
// split. If the goal is reached in time, the application goes to a group of the backers in r/clubs, all in the transaction of the last
// payment. If not, everybody gets back exactly what they paid.
//
// # The price
//
// It rises in six steps while the raise fills up. In the first sixth of the money one coin brings one token, in the last sixth 0.8 tokens: so the last
// price is 1.25 times the first. Nobody pays more than that. There is no other advantage for whoever is early, and no way to sell before the end: whoever
// changes their mind takes back what they paid.
//
// # The split
//
// At most half of the money goes to the developer at once, less a fee of 2.5% of that part. The rest is the treasury of the group. The developer can also get tokens
// that come in twelve monthly parts, at most a fifth of all, and a monthly budget that the holders can stop. All of this is fixed when the raise is opened.
// [Open] refuses terms with which somebody could pay the first price and at once take out more than that.
//
// # What is not verified
//
// Whether the application obeys its deed, what it is worth, who the backers are. A developer can back their own raise from other accounts, to reach the
// goal and collect their part of the money of the others. Look at how many backers there are, and how much came from the largest
// while the raise is open.
//
// # Coins
//
// What backers paid is counted in [Escrow], apart from what waits for developers and from fees. Before a raise has succeeded, it can only go back to who paid
// it. Nobody can stop a refund, and the fee recipient has no other power.
package raises

import (
	"chain"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/feeledger"
	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/tiers"
	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/apps"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/clubs"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
)

const (
	Denom = "ugnot"

	// FeeBps is taken from what the developer gets at once: 2.5%. Nobody can change it.
	FeeBps = int64(250)

	MinGoal   = int64(6_000_000)
	MaxGoal   = int64(1_000_000_000_000)
	MinPledge = int64(100_000) // but the rest of a raise can always be paid

	// Whoever makes the last payment also pays the network's deposit for the new group, more than 1 GNOT. So that nobody waits for somebody else to
	// do it, they get a part of the raise: 1% of the goal, and no more than 2 GNOT.
	ClosingBps = int64(100)
	MaxClosing = int64(2_000_000)

	MaxCashBps = int64(5_000) // what the developer can get at once
	MaxDevBps  = int64(2_000) // the developer's share of all tokens

	MaxBlocks = int64(1_500_000) // how long a raise can be open
	MinDay    = int64(20_000)    // the length of a day of the group, in blocks; about 23,350 are a real one
	TestDay   = int64(20)        // for rehearsals, which only the fee recipient can open
	MaxDay    = int64(30_000)

	bps         = int64(10_000)
	PageLimit   = 50
	RenderLimit = 30
)

// Steps is what one coin brings in each sixth of the money, in basis points of a token.
var steps = []int64{10_000, 9_600, 9_200, 8_800, 8_400, 8_000}

// States of a raise.
const (
	StateOpen      = "open"
	StateGraduated = "graduated"
	StateCancelled = "cancelled" // by the developer
	StateFailed    = "failed"    // the time is over, or the application is not locked here any more
)

type raise struct {
	id             int64
	path, name     string
	dev            address
	goal           int64
	cash, devShare int64 // basis points
	monthly        int64
	day            int64
	docURI, docSHA string
	seq            int64 // of the lock in deeds
	deadline       int64
	price          tiers.Schedule

	raised, tokens int64 // of those who are in now
	backers        int64 // how many have paid and not taken it back
	state          string
	made, closed   int64
	club           int64 // the group, or -1
}

type pledge struct{ coins, tokens int64 }

var (
	self address

	feeRecipient, nextFeeRecipient address

	raises = bptree.NewBPTreeN(8) // id -> *raise
	byApp  = bptree.NewBPTreeN(8) // path -> id of the last raise
	held   = bptree.NewBPTreeN(8) // raise and account -> *pledge, for all raises, so that a new one does not pay for a tree
	ledger = feeledger.MustNew(FeeBps)

	escrow, graduated, volume int64
)

func init(cur realm) {
	self = cur.Address()
	feeRecipient = unsafe.OriginCaller()
}

// --- developers ---

// Open begins a raise for the application at path. First consign its deed to [Address] with deeds.Consign for at least blocks blocks, best in the
// same transaction.
//
//   - name is that of the group and its token.
//   - goal is the money to raise, in ugnot.
//   - cashBps of it goes to the developer at once, the rest to the group.
//   - devBps of all tokens are for the developer, in twelve monthly parts.
//   - monthly is the budget that the developer gets from the group every month, until the holders decide something else.
//   - docURI and docSHA are the address and SHA-256 of the document that says what the backers get.
//   - blocks is how long the raise is open, and day the length of a day for the votes of the group, in blocks.
//
// Nothing of this can be changed. Owner of the deed only.
func Open(cur realm, path, name string, goal, cashBps, devBps, monthly int64, docURI, docSHA string, blocks, day int64) int64 {
	dev := cur.Previous().Address()
	if deeds.Owner(path) != dev {
		panic("only the deed's owner can raise money for it")
	}
	if old := latest(path); old != nil && old.stateNow() == StateOpen {
		panic("there is a raise already: number " + itoa(old.id))
	}
	apps.CheckText("name", name, 1, apps.MaxName, false)
	if len(name) > 64 {
		panic("name is too long")
	}
	assertRange("goal", goal, MinGoal, MaxGoal)
	assertRange("cashBps", cashBps, 0, MaxCashBps)
	assertRange("devBps", devBps, 0, MaxDevBps)
	assertRange("monthly", monthly, 0, goal)
	assertRange("blocks", blocks, 1, MaxBlocks)
	least := MinDay
	if dev == feeRecipient {
		least = TestDay
	}
	assertRange("day", day, least, MaxDay)
	assertDocument(docURI, docSHA)
	now := runtime.ChainHeight()
	agent, until, seq, live := deeds.Consignment(path)
	if !live || agent != self {
		panic("consign the deed to " + self.String() + " first")
	}
	if until < now+blocks {
		panic("the deed must be consigned for the whole raise")
	}

	r := &raise{
		id: Count(), path: path, name: name, dev: dev, goal: goal, cash: cashBps, devShare: devBps, monthly: monthly, day: day,
		docURI: docURI, docSHA: docSHA, seq: seq, deadline: now + blocks, price: schedule(goal),
		state: StateOpen, made: now, club: -1,
	}
	// If somebody left at once, they would get 97% of a share of the treasury, and later of what the application holds now. That must
	// not be more than the first price. The least tokens there can be are those of a raise in which nearly everybody pays the last price, because
	// somebody filled it up to there and then took their coins back. What the application says it owes is its own word, and is not taken off here.
	all := goal / 10 * 8
	all += devTokens(all, devBps)
	treasury := goal - goal*cashBps/bps + coinio.HeldAt(chain.PackageAddress(path), Denom)
	if treasury/100*97 > all {
		panic("with these terms the first backers could take out more than they paid: a larger part for you, or a higher goal")
	}
	raises.Set(pad(r.id), r)
	byApp.Set(path, r.id)
	chain.Emit("RaiseOpened", "raise", itoa(r.id), "path", path, "dev", dev.String(), "goal", itoa(goal), "deadline", itoa(r.deadline))
	return r.id
}

// Cancel ends a raise and unlocks the application. After the end of one that has failed it only unlocks. Developer only.
func Cancel(cur realm, id int64) {
	r := mustRaise(id)
	if cur.Previous().Address() != r.dev {
		panic("only the developer can end a raise")
	}
	switch s := r.stateNow(); s {
	case StateOpen:
		r.state, r.closed = StateCancelled, runtime.ChainHeight()
	case StateFailed:
	default:
		panic("the raise is " + s)
	}
	if agent, _, seq, live := deeds.Consignment(r.path); live && agent == self && seq == r.seq {
		deeds.Release(cross(cur), r.path)
	}
	chain.Emit("RaiseCancelled", "raise", itoa(id))
}

// Unlock releases a deed that was consigned here without a raise being opened. Owner only.
func Unlock(cur realm, path string) {
	if deeds.Owner(path) != cur.Previous().Address() {
		panic("only the deed's owner may unlock")
	}
	if r := latest(path); r != nil && r.stateNow() == StateOpen {
		panic("there is an open raise: cancel it")
	}
	deeds.Release(cross(cur), path)
}

// Claim pays account what it is owed from raises that have succeeded. Anyone may call it.
func Claim(cur realm, account address) {
	amount, err := ledger.WithdrawAll(account.String())
	if err != nil {
		panic(err)
	}
	if amount == 0 {
		panic("nothing to claim")
	}
	coinio.Payout(0, cur, account, Denom, amount)
	chain.Emit("Claimed", "to", account.String(), "amount", itoa(amount))
}

// --- backers ---

// Pledge puts the attached coins into a raise, for at least minTokens tokens. What is more than the goal needs comes back at once. The
// payment that reaches the goal hands over the application and makes the group, and brings 1% of the goal back, at most 2 GNOT. Direct wallet calls only.
func Pledge(cur realm, id, minTokens int64) int64 {
	who, sent := coinio.Receive(0, cur, Denom)
	r := mustRaise(id)
	if s := r.stateNow(); s != StateOpen {
		panic("the raise is " + s)
	}
	if who == r.dev {
		panic("this is your own raise")
	}
	coins, rest := sent, r.goal-r.raised
	if coins > rest {
		coins = rest
	}
	if coins < MinPledge && coins < rest {
		panic("put in at least " + itoa(MinPledge) + Denom)
	}
	tokens := r.tokensAt(r.raised+coins) - r.tokensAt(r.raised)
	if tokens < minTokens || tokens == 0 && coins < rest { // the last millionth of a coin may bring nothing, and must not hold up the raise
		panic("this brings " + itoa(tokens) + " tokens now")
	}
	p, _ := held.Get(r.key(who)).(*pledge)
	if p == nil {
		p = &pledge{}
		held.Set(r.key(who), p)
		r.backers++
	}
	p.coins += coins
	p.tokens += tokens
	r.raised += coins
	r.tokens += tokens
	escrow += coins
	chain.Emit("Pledged", "raise", itoa(id), "who", who.String(), "coins", itoa(coins), "tokens", itoa(tokens))
	back := sent - coins
	if r.raised == r.goal {
		back += r.graduate(0, cur)
	}
	if back > 0 {
		coinio.Payout(0, cur, who, Denom, back)
	}
	return tokens
}

// graduate is the only way out of the books for the money of a raise that has succeeded. It returns what the last payer gets of it.
func (r *raise) graduate(_ int, rlm realm) int64 {
	if !rlm.IsCurrent() {
		panic("not the current realm")
	}
	r.state, r.closed = StateGraduated, runtime.ChainHeight()
	escrow -= r.goal
	graduated++
	volume += r.goal
	cash, closing := r.goal*r.cash/bps, r.closing()
	if cash > 0 {
		ledger.MustDeposit(r.dev.String(), cash, FeeBps)
	}
	home := clubs.Next()
	coinio.Payout(0, rlm, home, Denom, r.goal-cash-closing)
	deeds.Convey(cross(rlm), r.path, home)
	r.club = clubs.Found(cross(rlm), r.path, r.name, r.dev, r.tokens, devTokens(r.tokens, r.devShare), r.monthly, r.goal, r.day)
	if clubs.AddressOf(r.club) != home || deeds.Owner(r.path) != home || clubs.BalanceOf(r.club, self) != r.tokens {
		panic("the group did not get what it should")
	}
	chain.Emit("Graduated", "raise", itoa(r.id), "path", r.path, "group", itoa(r.club), "raised", itoa(r.goal), "cash", itoa(cash), "closing", itoa(closing))
	return closing
}

func (r *raise) closing() int64 {
	if n := r.goal * ClosingBps / bps; n < MaxClosing {
		return n
	}
	return MaxClosing
}

// Unpledge takes back everything that the caller has put into a raise: at any time before it succeeds, and also after it has failed or was cancelled.
// Nobody else can do it for them, because the network returns its deposit to whoever calls.
func Unpledge(cur realm, id int64) {
	r := mustRaise(id)
	if r.state == StateGraduated {
		panic("the raise is " + r.state)
	}
	who := cur.Previous().Address()
	p := r.take(who)
	r.backers--
	r.raised -= p.coins
	r.tokens -= p.tokens
	escrow -= p.coins
	coinio.Payout(0, cur, who, Denom, p.coins)
	chain.Emit("Returned", "raise", itoa(r.id), "who", who.String(), "coins", itoa(p.coins))
}

// Collect gives the caller their tokens once the raise has succeeded.
func Collect(cur realm, id int64) {
	r := mustRaise(id)
	if r.state != StateGraduated {
		panic("the raise is " + r.stateNow())
	}
	backer := cur.Previous().Address()
	p := r.take(backer)
	clubs.Transfer(cross(cur), r.club, backer, p.tokens)
	chain.Emit("Collected", "raise", itoa(id), "who", backer.String(), "tokens", itoa(p.tokens))
}

// take removes a backer from the books. It must be followed by a payment of what they had.
func (r *raise) take(who address) *pledge {
	p, _ := held.Get(r.key(who)).(*pledge)
	if p == nil {
		panic("nothing is here for this account")
	}
	held.Remove(r.key(who))
	return p
}

// --- fees ---

// NominateFeeRecipient begins to hand over the right to receive fees. AcceptFeeRecipient completes it.
func NominateFeeRecipient(cur realm, to address) {
	if cur.Previous().Address() != feeRecipient {
		panic("fee recipient only")
	}
	if !to.IsValid() || string(to) != strings.ToLower(string(to)) || to == self {
		panic("address must be valid, lowercase, and not this realm")
	}
	nextFeeRecipient = to
	chain.Emit("FeeRecipientNominated", "to", to.String())
}

func AcceptFeeRecipient(cur realm) {
	who := cur.Previous().Address()
	if nextFeeRecipient == "" || who != nextFeeRecipient {
		panic("caller is not the nominee")
	}
	feeRecipient, nextFeeRecipient = who, ""
	chain.Emit("FeeRecipientChanged", "to", who.String())
}

// WithdrawFees pays the accrued fees to the fee recipient. Anyone may call it.
func WithdrawFees(cur realm) {
	amount := ledger.WithdrawFees()
	if amount == 0 {
		panic("no fees accrued")
	}
	coinio.Payout(0, cur, feeRecipient, Denom, amount)
	chain.Emit("FeesWithdrawn", "to", feeRecipient.String(), "amount", itoa(amount))
}

// --- views ---

// Address is the agent to name in deeds.Consign.
func Address() address { return self }

func Count() int64                { return int64(raises.Size()) }
func Escrow() int64               { return escrow }
func Graduated() int64            { return graduated }
func Volume() int64               { return volume }
func FeesAccrued() int64          { return ledger.FeesAccrued() }
func FeeRecipient() address       { return feeRecipient }
func ClaimableOf(a address) int64 { return ledger.BalanceOf(a.String()) }
func Held() int64                 { return coinio.HeldAt(self, Denom) }
func State(id int64) string       { return mustRaise(id).stateNow() }

// Of returns the id of the last raise for the application at path, or -1.
func Of(path string) int64 {
	if r := latest(path); r != nil {
		return r.id
	}
	return -1
}

// Quote returns what coins would bring in a raise now, and how many of them it can still take.
func Quote(id, coins int64) (tokens, taken int64) {
	r := mustRaise(id)
	if r.stateNow() != StateOpen || coins <= 0 {
		return 0, 0
	}
	if rest := r.goal - r.raised; coins > rest {
		coins = rest
	}
	return r.tokensAt(r.raised+coins) - r.tokensAt(r.raised), coins
}

// PledgeOf returns what waits for an account in a raise: coins that it can take back, or tokens that it can collect.
func PledgeOf(id int64, who address) (coins, tokens int64) {
	if p, _ := held.Get(mustRaise(id).key(who)).(*pledge); p != nil {
		return p.coins, p.tokens
	}
	return 0, 0
}

// JSON returns a raise as a JSON object. largest, the most that one account has put in, is left out of [List].
func JSON(id int64) string {
	r := mustRaise(id)
	s := r.json()
	return s[:len(s)-1] + `,"largest":` + itoa(r.largest()) + `}`
}

func (r *raise) json() string {
	id, all := r.id, r.tokensAt(r.goal)
	if r.state == StateGraduated {
		all = r.tokens
	}
	return `{"id":` + itoa(id) + `,"path":` + strconv.Quote(r.path) + `,"name":` + apps.JSONString(r.name) + `,"dev":"` + r.dev.String() +
		`","goal":` + itoa(r.goal) + `,"cash":` + itoa(r.cash) + `,"devShare":` + itoa(r.devShare) + `,"monthly":` + itoa(r.monthly) + `,"day":` + itoa(r.day) +
		`,"docURI":` + apps.JSONString(r.docURI) + `,"docSHA":"` + r.docSHA + `","deadline":` + itoa(r.deadline) + `,"raised":` + itoa(r.raised) + `,"tokens":` + itoa(r.tokens) +
		`,"closing":` + itoa(r.closing()) + `,"supply":` + itoa(all+devTokens(all, r.devShare)) + `,"backers":` + itoa(r.backers) + `,"state":"` + r.stateNow() +
		`","made":` + itoa(r.made) + `,"closed":` + itoa(r.closed) + `,"club":` + itoa(r.club) + `,"net":` + itoa(net(r.path)) + `,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// List returns at most limit raises, up to [PageLimit], the newest first, after skipping offset: one JSON object per line.
func List(offset, limit int) string {
	if offset < 0 || limit < 1 || limit > PageLimit {
		panic("offset must not be negative and limit must be 1.." + strconv.Itoa(PageLimit))
	}
	var out []string
	raises.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, v.(*raise).json())
		return false
	})
	return strings.Join(out, "\n")
}

// Render lists the newest raises, or shows the one whose number is path.
func Render(path string) string {
	if path != "" {
		id, err := strconv.ParseInt(path, 10, 64)
		if err != nil || id < 0 || id >= Count() {
			return "unknown raise\n"
		}
		r := mustRaise(id)
		return "# " + sanitize.InlineText(r.name) + "\n\n- application: " + sanitize.InlineText(r.path) + "\n- state: " + r.stateNow() + "\n- raised: " + itoa(r.raised) + " of " + itoa(r.goal) + Denom +
			"\n- open until height: " + itoa(r.deadline) + "\n- to the developer at once: " + percent(r.cash) + " of it, less a fee of 2.5%\n- the developer's share of the tokens: " + percent(r.devShare) + ", in twelve monthly parts" +
			"\n- the developer's budget: " + itoa(r.monthly) + Denom + " a month, until the holders decide something else\n- a day of the group is " + itoa(r.day) + " blocks, and a month 30 of them; a real day has about 23,350\n- document: " + sanitize.InlineText(r.docURI) + "\n- its SHA-256: " + r.docSHA +
			"\n\nUntil the goal is reached, every backer can take back what they paid. Nobody has checked whether the application obeys its owner.\n"
	}
	out := "# Raises\n\nPeople fund an application together, and own it together if the goal is reached.\n\n- succeeded: " + itoa(graduated) + ", for " + itoa(volume) + Denom + "\n- waiting for a goal: " + itoa(escrow) + Denom +
		"\n\n| raise | application | raised | goal | state |\n|---|---|---|---|---|\n"
	raises.ReverseIterateByOffset(0, RenderLimit, func(_ string, v any) bool {
		r := v.(*raise)
		out += "| " + itoa(r.id) + " " + sanitize.TableCell(r.name) + " | " + sanitize.TableCell(r.path) + " | " + itoa(r.raised) + Denom + " | " + itoa(r.goal) + Denom + " | " + r.stateNow() + " |\n"
		return false
	})
	return out
}

// --- internals ---

// stateNow is the only definition of "open": the time is not over, and the application is still locked here as it was in the beginning.
func (r *raise) stateNow() string {
	if r.state != StateOpen {
		return r.state
	}
	agent, _, seq, live := deeds.Consignment(r.path)
	if runtime.ChainHeight() >= r.deadline || !live || agent != self || seq != r.seq || deeds.Owner(r.path) != r.dev {
		return StateFailed
	}
	return StateOpen
}

// schedule is the price of a raise: each sixth of the money at its step.
func schedule(goal int64) tiers.Schedule {
	edges := []int64{}
	for i := int64(1); i < int64(len(steps)); i++ {
		edges = append(edges, goal/int64(len(steps))*i)
	}
	s, err := tiers.New(edges, steps)
	if err != nil {
		panic(err)
	}
	return s
}

// tokensAt is how many tokens the first coins of a raise bring.
func (r *raise) tokensAt(coins int64) int64 {
	n, err := r.price.Charge(coins)
	if err != nil {
		panic(err)
	}
	return n
}

// devTokens is what the developer gets so that it is share of all tokens.
func devTokens(sold, share int64) int64 { return sold / (bps - share) * share }

// largest is the most that one account has in the raise, of the first 300 in the books. After it has succeeded this says nothing any more, and is 0.
func (r *raise) largest() (most int64) {
	if r.state == StateGraduated {
		return 0
	}
	n := 0
	held.Iterate(pad(r.id)+" ", pad(r.id)+"!", func(_ string, v any) bool {
		if c := v.(*pledge).coins; c > most {
			most = c
		}
		n++
		return n == 300
	})
	return most
}

func (r *raise) key(who address) string { return pad(r.id) + " " + who.String() }

func net(path string) int64 {
	return coinio.HeldAt(chain.PackageAddress(path), Denom) - deeds.Owed(path)
}

func mustRaise(id int64) *raise {
	if id < 0 || id >= Count() {
		panic("unknown raise")
	}
	return raises.Get(pad(id)).(*raise)
}

func latest(path string) *raise {
	if id, ok := byApp.Get(path).(int64); ok {
		return mustRaise(id)
	}
	return nil
}

func assertRange(what string, n, min, max int64) {
	if n < min || n > max {
		panic(what + " must be " + itoa(min) + ".." + itoa(max))
	}
}

func assertDocument(uri, sha string) {
	if len(uri) > 300 || !(strings.HasPrefix(uri, "gno.land/") || strings.HasPrefix(uri, "https://") || strings.HasPrefix(uri, "ipfs://")) {
		panic("document address must be a gno.land/ file, https:// or ipfs://, at most 300 bytes")
	}
	for i := 0; i < len(uri); i++ {
		if c := uri[i]; c <= ' ' || c > '~' || strings.IndexByte("\"'<>()[]\\`|", c) >= 0 {
			panic("document address contains a character that is not allowed")
		}
	}
	if len(sha) != 64 {
		panic("document hash must be 64 lowercase hex characters")
	}
	for i := 0; i < len(sha); i++ {
		if c := sha[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			panic("document hash must be 64 lowercase hex characters")
		}
	}
}

func percent(n int64) string { return itoa(n/100) + "." + itoa(n%100/10) + itoa(n%10) + "%" }

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

// pad makes numbers sort in order as tree keys.
func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}
