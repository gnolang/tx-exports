// Realm clubs keeps groups that own an application together. A group has a token: it is a vote, and a share of the group's coins that
// its holder can take out at any time.
//
// Groups come from r/raises only: when a raise reaches its goal, the application goes to the group, a part of the money is its treasury,
// and the backers get the tokens.
//
// # An address for every group
//
// Every group has an address of its own, see [AddressOf]: a sub-realm of this one. It owns the deed in r/deeds and holds the
// coins. So what an application pays to its owner reaches the right group by itself, and no group can touch what another one has.
//
// # What holders can decide, and nothing else
//
//   - a budget: who gets how much every month, never more than 5% of the coins
//   - who operates the application
//   - to put the application up for sale on the marketplace r/nile, or to stop that
//
// There is no way to pay anybody anything else, because that is how groups are robbed. To vote, tokens are locked before the vote opens and
// until it ends. A vote that turns to yes on its last day goes on for another day, so that nobody decides in the last moment what others cannot answer any
// more. What is decided happens only after a while in which everybody can leave; to stop a budget or a sale needs no such while after its vote.
//
// # Leaving
//
// [Leave] burns tokens and pays their share of the group's coins, less 3% that stays for the others. It works at any time and needs nobody's
// consent. It counts the coins of the group, not those that the application holds, and not what the application may be worth. When the application is sold, there is no 3%.
//
// # What this realm cannot do
//
// It cannot call the application, because it does not know it: the operator does that. An application that ignores its deed is not
// bound by anything here. What only an owner can do in an application, and not an operator, nobody can do for a group.
package clubs

import (
	"chain"
	"chain/runtime"
	"math/bits"
	"strconv"
	"strings"

	"gno.land/p/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/coinio"
	"gno.land/p/nt/bptree/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/apps"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/deeds/v2"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/nile/v2"
	"gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/reviews"
	"gno.land/r/nt/grc20reg/v0"
)

const (
	Denom = "ugnot"

	// Decimals of every group's token. One token is 1,000,000 of its smallest unit.
	Decimals = 6

	// Founder is the only realm that can make groups.
	Founder = "gno.land/r/g1ut6uspuh73e02yauxpmyt8g3wwddaq8utagvm3/raises"

	// StayBps of what somebody takes out by leaving stays with the others: 3%.
	StayBps = int64(300)

	// BudgetBps is the most a budget pays in a month: 5% of the group's coins at that moment.
	BudgetBps = int64(500)

	// Times, in the group's days. A day is as many blocks as the group was founded with.
	Notice    = int64(1)  // from a proposal to the opening of its vote: the time to lock tokens
	Voting    = int64(3)  // the vote
	Delay     = int64(2)  // from the end of the vote until it can be done: the time to leave
	Window    = int64(7)  // how long it can be done
	Month     = int64(30) // from one payment of a budget, and one part of the developer's tokens, to the next
	SaleDays  = int64(14) // how long an application is for sale
	VestParts = int64(12)

	// What a decision needs, in basis points of all tokens that voted for it, besides more votes for it than against.
	StopBps     = int64(1_000) // to stop a budget
	DecideBps   = int64(2_500) // a budget, to stop a sale
	OperatorBps = int64(3_300)
	SaleBps     = int64(5_000) // more than this

	// ProposeBps of all tokens must be locked by whoever proposes something.
	ProposeBps = int64(100)

	bps         = int64(10_000)
	PageLimit   = 50
	RenderLimit = 30
)

// Kinds of proposals.
const (
	KindBudget   = "budget"
	KindOperator = "operator"
	KindSale     = "sale"
	KindUnlist   = "unlist"
)

type club struct {
	id     int64
	path   string // of the application
	name   string
	token  *grc20.Token
	ledger *grc20.PrivateLedger // never leaves this realm
	dev    address
	day    int64 // blocks
	made   int64
	epoch  int64 // of the deed when the group got it. If the application ever comes back, that is not this group any more

	born    int64 // tokens the backers got
	devLeft int64 // the developer's tokens that do not exist yet
	devPart int64 // what comes every month
	devNext int64 // when the next part comes

	payee   address
	monthly int64
	next    int64 // when the budget can be paid again

	least   int64 // the lowest price at which the application may be offered
	listing int64 // the group's last listing on the marketplace, or -1

	proposed int64    // how many proposals there were
	decided  [3]int64 // the newest one that was carried out, of budgets, operators and sales
}

type lock struct {
	amount int64
	since  int64 // when tokens were last added
	until  int64 // it cannot be opened before
}

type proposal struct {
	n        int64
	kind     string
	by, who  address // who is the payee or the operator
	amount   int64   // a month's budget, or a price
	uri, sha string  // the offer for the buyer of the application
	opens    int64
	yes, no  int64
	late     int64 // blocks added at the end, because it turned to yes on its last day
	all      int64 // tokens there were when it was proposed: what it needs is measured by this
	done     bool
}

var (
	self  string // this realm's path
	clubs = bptree.NewBPTreeN(8)
	byApp = bptree.NewBPTreeN(8) // path of an application -> the id of its last group
	ids   seqid.ID

	// Shared by all groups, so that a new group does not pay for trees of its own. Every key begins with the group.
	locks     = bptree.NewBPTreeN(8) // group and account -> *lock
	proposals = bptree.NewBPTreeN(8) // group and number -> *proposal
	last      = bptree.NewBPTreeN(8) // group and account -> number of its last proposal
	votes     = bptree.NewBPTreeN(8) // group, number and account -> true for yes
)

func init(cur realm) { self = cur.PkgPath() }

// --- founding ---

// Next returns the address that the next group will have. The founder sends it the treasury and the deed, and then calls [Found].
func Next() address { return AddressOf(Count()) }

// Found makes a group that owns the application at path already. All tokens of the backers go to the founder, who hands them out. dev becomes the
// operator, gets monthly ugnot every month until the holders decide something else, and devTokens in twelve monthly parts.
// least is the lowest price at which the application can be offered at first. day is the length of a day in blocks. [Founder] only.
func Found(cur realm, path, name string, dev address, sold, devTokens, monthly, least, day int64) int64 {
	if cur.Previous().PkgPath() != Founder {
		panic("only " + Founder + " founds groups")
	}
	id := Count()
	if deeds.Owner(path) != AddressOf(id) {
		panic("the group does not own the application")
	}
	if sold <= 0 || devTokens < 0 || monthly < 0 || least < 0 || day <= 0 {
		panic("a figure is out of range")
	}
	token, ledger := grc20.NewToken(name, "C"+itoa(id), Decimals, ids.Next(), cur)
	now := runtime.ChainHeight()
	c := &club{
		id: id, path: path, name: name, token: token, ledger: ledger, dev: dev, day: day, made: now, epoch: deeds.Epoch(path),
		born: sold, devLeft: devTokens, devPart: (devTokens + VestParts - 1) / VestParts, devNext: now + Month*day,
		payee: dev, monthly: monthly, next: now + Month*day, least: least, listing: -1, decided: [3]int64{-1, -1, -1},
	}
	clubs.Set(pad(id), c)
	byApp.Set(path, id)
	must(ledger.Mint(cur.Previous().Address(), sold))
	grc20reg.Register(cross(cur), token, "")
	sub := cur.Sub(subpath(id))
	deeds.SetOperator(cross(sub), path, dev)
	chain.Emit("GroupFounded", "group", itoa(id), "path", path, "address", AddressOf(id).String(), "tokens", itoa(sold), "devTokens", itoa(devTokens))
	return id
}

// --- the token ---

// Transfer sends the caller's tokens of a group.
func Transfer(cur realm, id int64, to address, amount int64) {
	c := mustClub(id)
	assertReceiver(c, to)
	must(c.ledger.Transfer(cur.Previous().Address(), to, positive(amount)))
}

// Approve lets spender send up to amount of the caller's tokens with [TransferFrom].
func Approve(cur realm, id int64, spender address, amount int64) {
	must(mustClub(id).ledger.Approve(cur.Previous().Address(), spender, amount))
}

// TransferFrom sends tokens of an account that has allowed it with [Approve].
func TransferFrom(cur realm, id int64, from, to address, amount int64) {
	c := mustClub(id)
	assertReceiver(c, to)
	must(c.ledger.TransferFrom(from, cur.Previous().Address(), to, positive(amount)))
}

// --- leaving ---

// Leave burns tokens of the caller and pays their share of the group's coins, at least minOut ugnot, or does nothing. While the group owns
// the application, 3% of the share stays with the others, and the last 1% of the tokens cannot leave, so that somebody can still decide. Locked tokens must
// be unlocked first. Money that waits for the group at the marketplace is collected before.
func Leave(cur realm, id, tokens, minOut int64) int64 {
	c := mustClub(id)
	who := cur.Previous().Address()
	positive(tokens)
	c.collect(0, cur)
	if left := c.token.TotalSupply() - tokens; c.owns() && left < (c.born+99)/100 {
		panic("the last tokens stay as long as the group owns the application: sell it first")
	}
	if c.token.BalanceOf(who) < tokens {
		panic("you have " + itoa(c.token.BalanceOf(who)) + " tokens that are not locked")
	}
	out := c.worth(tokens)
	if out <= 0 || out < minOut {
		panic("the share is " + itoa(out) + Denom + " now")
	}
	must(c.ledger.Burn(who, tokens))
	sub := cur.Sub(subpath(id))
	coinio.Payout(0, sub, who, Denom, out)
	chain.Emit("Left", "group", itoa(id), "who", who.String(), "tokens", itoa(tokens), "paid", itoa(out))
	return out
}

// worth is what tokens bring if their holder leaves now.
func (c *club) worth(tokens int64) int64 {
	all := c.all()
	if tokens <= 0 || all <= 0 || tokens > all {
		return 0
	}
	share := mulDiv(c.coins()+nile.ClaimableOf(AddressOf(c.id)), tokens, all) // Leave brings home first what waits after a sale
	if share == 0 || !c.owns() {
		return share
	}
	return share - (mulDiv(share, StayBps, bps) + 1)
}

// all counts the developer's tokens that are still to come: whoever leaves must not take their part.
func (c *club) all() int64 {
	if !c.owns() {
		return c.token.TotalSupply()
	}
	return c.token.TotalSupply() + c.devLeft
}

// collect takes over what the marketplace owes the group for its application.
func (c *club) collect(_ int, rlm realm) {
	if !rlm.IsCurrent() {
		panic("not the current realm")
	}
	if a := AddressOf(c.id); nile.ClaimableOf(a) > 0 {
		nile.Claim(cross(rlm), a)
	}
}

// Collect takes over what the marketplace owes the group for its application. Anyone may call it.
func Collect(cur realm, id int64) { mustClub(id).collect(0, cur) }

// --- voting ---

// Lock puts the caller's tokens aside for voting. They count in every vote that opens later. Adding tokens makes all that the caller
// has locked count as locked now.
func Lock(cur realm, id, amount int64) {
	c := mustClub(id)
	who := cur.Previous().Address()
	must(c.ledger.Transfer(who, lockAddress(id), positive(amount)))
	l, _ := locks.Get(c.key(who)).(*lock)
	if l == nil {
		l = &lock{}
		locks.Set(c.key(who), l)
	}
	l.amount += amount
	l.since = runtime.ChainHeight()
	chain.Emit("Locked", "group", itoa(id), "who", who.String(), "amount", itoa(amount))
}

// Unlock gives the caller's tokens back. Who voted against a proposal waits for the end of its vote, who voted for it until it can be done.
func Unlock(cur realm, id int64) {
	c := mustClub(id)
	who := cur.Previous().Address()
	l, _ := locks.Get(c.key(who)).(*lock)
	if l == nil {
		panic("you have no locked tokens")
	}
	if now := runtime.ChainHeight(); now < l.until && c.owns() {
		panic("your vote keeps them locked until height " + itoa(l.until))
	}
	locks.Remove(c.key(who))
	must(c.ledger.Transfer(lockAddress(id), who, l.amount))
	chain.Emit("Unlocked", "group", itoa(id), "who", who.String(), "amount", itoa(l.amount))
}

// ProposeBudget proposes that payee gets monthly ugnot every month instead of what holds now. 0 stops the budget, and that works as soon as
// the vote has ended. The payee can be the application's own address, to put coins into it.
func ProposeBudget(cur realm, id int64, payee address, monthly int64) int64 {
	if monthly < 0 {
		panic("a budget cannot be negative")
	}
	assertAddress(payee)
	return propose(0, cur, id, &proposal{kind: KindBudget, who: payee, amount: monthly})
}

// ProposeOperator proposes who operates the application. If it is not the developer, no more tokens come to the developer.
func ProposeOperator(cur realm, id int64, who address) int64 {
	assertAddress(who)
	if who == AddressOf(id) {
		panic("the group itself cannot operate")
	}
	return propose(0, cur, id, &proposal{kind: KindOperator, who: who})
}

// ProposeSale proposes to offer the application on the marketplace for price, for 14 days. The document at docURI, with the SHA-256
// docSHA, says what the buyer gets. See [Least] for the lowest price. When the application is put up it must not hold more than the price; what
// it earns after that goes to the buyer. Somebody can buy it in the same block, also one of those who voted for it.
func ProposeSale(cur realm, id, price int64, docURI, docSHA string) int64 {
	if price < nile.MinPrice || price > nile.MaxPrice {
		panic("the price is out of range")
	}
	assertDocument(docURI, docSHA)
	return propose(0, cur, id, &proposal{kind: KindSale, amount: price, uri: docURI, sha: docSHA})
}

// ProposeUnlist proposes to end the sale.
func ProposeUnlist(cur realm, id int64) int64 {
	return propose(0, cur, id, &proposal{kind: KindUnlist})
}

func propose(_ int, rlm realm, id int64, p *proposal) int64 {
	if !rlm.IsCurrent() {
		panic("not the current realm")
	}
	c := mustClub(id)
	c.assertOwns()
	who := rlm.Previous().Address()
	now := runtime.ChainHeight()
	l, _ := locks.Get(c.key(who)).(*lock)
	if l == nil || l.amount < c.part(ProposeBps) {
		panic("whoever proposes something locks at least " + itoa(c.part(ProposeBps)) + " tokens first")
	}
	if n, ok := last.Get(c.key(who)).(int64); ok && now < c.proposal(n).ends(c) {
		panic("your proposal " + itoa(n) + " is still being voted on")
	}
	c.vest() // or the developer could hold this back, to have more tokens in the middle of a vote
	p.n, p.by, p.opens, p.all = c.proposed, who, now+Notice*c.day, c.token.TotalSupply()
	if end := p.ends(c); end > l.until {
		l.until = end // the same tokens propose one thing at a time
	}
	c.proposed++
	proposals.Set(pad(id)+" "+pad(p.n), p)
	last.Set(c.key(who), p.n)
	chain.Emit("Proposed", "group", itoa(id), "proposal", itoa(p.n), "kind", p.kind, "by", who.String(), "opens", itoa(p.opens))
	return p.n
}

// Vote votes with all tokens that the caller has locked. They must have been locked before the vote opened. A vote cannot be changed.
func Vote(cur realm, id, n int64, yes bool) {
	c := mustClub(id)
	p := c.proposal(n)
	who := cur.Previous().Address()
	now := runtime.ChainHeight()
	if now < p.opens || now >= p.ends(c) {
		panic("the vote is open from height " + itoa(p.opens) + " to " + itoa(p.ends(c)))
	}
	l, _ := locks.Get(c.key(who)).(*lock)
	if l == nil {
		panic("lock tokens to vote")
	}
	if l.since >= p.opens {
		panic("these tokens were locked after the vote had opened")
	}
	if votes.Has(c.voteKey(n, who)) {
		panic("you have voted already")
	}
	votes.Set(c.voteKey(n, who), yes)
	passed := p.passes()
	if yes {
		p.yes += l.amount
	} else {
		p.no += l.amount
	}
	if left := p.ends(c) - now; !passed && p.passes() && left < c.day {
		p.late += c.day - left
	}
	until := p.ends(c)
	if yes {
		until = p.ready(c)
	}
	if until > l.until {
		l.until = until
	}
	chain.Emit("Voted", "group", itoa(id), "proposal", itoa(n), "who", who.String(), "yes", strconv.FormatBool(yes), "tokens", itoa(l.amount))
}

// Execute does what was decided. Anyone may call it, once, in the seven days after everybody had time to leave. A new operator
// can be appointed for 14 days longer, because nobody can while the application is for sale.
func Execute(cur realm, id, n int64) {
	c := mustClub(id)
	p := c.proposal(n)
	if s := p.state(c); s != "ready" {
		panic("the proposal is " + s)
	}
	c.assertOwns()
	p.done = true
	c.decided[p.topic()] = p.n
	sub := cur.Sub(subpath(id))
	now := runtime.ChainHeight()
	switch p.kind {
	case KindBudget:
		c.payee, c.monthly = p.who, p.amount
	case KindOperator:
		if p.who != c.dev {
			c.vest()
			c.devLeft = 0
		}
		deeds.SetOperator(cross(sub), c.path, p.who)
	case KindSale:
		least := Least(id)
		if p.amount < least {
			panic("the application must not be offered below " + itoa(least) + Denom)
		}
		c.least = least
		if net := nile.Net(c.path); p.amount < net {
			panic("the application holds " + itoa(net) + Denom + ", more than the price")
		}
		deeds.Consign(cross(sub), c.path, nile.Address(), now+SaleDays*c.day)
		c.listing = nile.List(cross(sub), c.path, p.amount, p.uri, p.sha)
	case KindUnlist:
		nile.Cancel(cross(sub), nile.ActiveListing(c.path))
	}
	chain.Emit("Executed", "group", itoa(id), "proposal", itoa(n), "kind", p.kind)
}

// Least is the lowest price at which the group may offer its application: at first what was raised for it. If it stood on
// the marketplace for all its days and nobody bought it, the next price may be a fifth lower.
func Least(id int64) int64 {
	c := mustClub(id)
	if c.listing >= 0 && nile.State(c.listing) == nile.StateExpired {
		if price, _, _ := nile.Quote(c.listing); price-price/5 < c.least {
			return price - price/5
		}
	}
	return c.least
}

// --- what comes every month ---

// Pay pays the budget of a month to its payee: at most 5% of the group's coins. A month in which nobody calls it is not made up
// for. Anyone may call it.
func Pay(cur realm, id int64) int64 {
	c := mustClub(id)
	c.assertOwns()
	now := runtime.ChainHeight()
	if c.monthly == 0 {
		panic("there is no budget")
	}
	if now < c.next {
		panic("the next payment is at height " + itoa(c.next))
	}
	amount := mulDiv(c.coins(), BudgetBps, bps)
	if c.monthly < amount {
		amount = c.monthly
	}
	if amount <= 0 {
		panic("the group has no coins for this")
	}
	c.next = now + Month*c.day
	sub := cur.Sub(subpath(id))
	coinio.Payout(0, sub, c.payee, Denom, amount)
	chain.Emit("BudgetPaid", "group", itoa(id), "to", c.payee.String(), "amount", itoa(amount))
	return amount
}

// Vest gives the developer the tokens of the months that have passed. Anyone may call it. After a sale nothing comes any more, not even what was due before: so the
// developer calls it in time.
func Vest(cur realm, id int64) int64 {
	c := mustClub(id)
	c.assertOwns()
	n := c.vest()
	if n == 0 {
		panic("nothing has come due")
	}
	chain.Emit("Vested", "group", itoa(id), "to", c.dev.String(), "tokens", itoa(n))
	return n
}

func (c *club) vest() (n int64) {
	for now := runtime.ChainHeight(); c.devLeft > 0 && now >= c.devNext; c.devNext += Month * c.day {
		part := c.devPart
		if part > c.devLeft {
			part = c.devLeft
		}
		c.devLeft -= part
		n += part
	}
	if n > 0 {
		must(c.ledger.Mint(c.dev, n))
	}
	return n
}

// --- the operator ---

// SavePage writes the application's page in r/apps, which asks for its owner. Operator only.
func SavePage(cur realm, id int64, name, line, about, category, url, news, next, docURI, docSHA string) {
	c := mustOperator(0, cur, id)
	sub := cur.Sub(subpath(id))
	apps.Save(cross(sub), c.path, name, line, about, category, url, news, next, docURI, docSHA)
}

// SetIcon sets the icon of that page. Operator only.
func SetIcon(cur realm, id int64, icon string) {
	c := mustOperator(0, cur, id)
	sub := cur.Sub(subpath(id))
	apps.SetIcon(cross(sub), c.path, icon)
}

// Answer answers a review in r/reviews. Operator only.
func Answer(cur realm, id int64, author address, text string) {
	c := mustOperator(0, cur, id)
	sub := cur.Sub(subpath(id))
	reviews.Answer(cross(sub), c.path, author, text)
}

func mustOperator(_ int, rlm realm, id int64) *club {
	if !rlm.IsCurrent() {
		panic("not the current realm")
	}
	c := mustClub(id)
	c.assertOwns()
	if rlm.Previous().Address() != deeds.Operator(c.path) {
		panic("only the operator")
	}
	return c
}

// --- proposals ---

func (p *proposal) ends(c *club) int64 { return p.opens + Voting*c.day + p.late }

// ready is when it can be done. To stop a budget or a sale needs no time to leave.
func (p *proposal) ready(c *club) int64 {
	if p.kind == KindBudget && p.amount == 0 || p.kind == KindUnlist {
		return p.ends(c)
	}
	return p.ends(c) + Delay*c.day
}

// topic says what newer proposals make older ones pointless: 0 for budgets, 1 for operators, 2 for sales.
func (p *proposal) topic() int {
	switch p.kind {
	case KindBudget:
		return 0
	case KindOperator:
		return 1
	}
	return 2
}

// passes says whether the votes are enough.
func (p *proposal) passes() bool {
	if p.yes <= p.no {
		return false
	}
	switch p.kind {
	case KindSale:
		return p.yes > mulDiv(p.all, SaleBps, bps)
	case KindOperator:
		return p.yes >= mulDiv(p.all, OperatorBps, bps)
	case KindBudget:
		if p.amount == 0 {
			return p.yes >= mulDiv(p.all, StopBps, bps)
		}
	}
	return p.yes >= mulDiv(p.all, DecideBps, bps)
}

func (p *proposal) state(c *club) string {
	now := runtime.ChainHeight()
	switch {
	case p.done:
		return "done"
	case !c.owns():
		return "over"
	case now < p.opens:
		return "announced"
	case now < p.ends(c):
		return "voting"
	case !p.passes():
		return "rejected"
	case p.n < c.decided[p.topic()]:
		return "overtaken" // something newer about the same has been carried out
	case now < p.ready(c):
		return "accepted"
	case now < p.ready(c)+Window*c.day:
		return "ready"
	case p.kind == KindOperator && now < p.ready(c)+(Window+SaleDays)*c.day:
		return "ready" // while the application is for sale nobody can be appointed
	}
	return "lapsed"
}

// part is a share of all tokens there are, in basis points.
func (c *club) part(of int64) int64 { return mulDiv(c.token.TotalSupply(), of, bps) }

// --- views ---

// AddressOf returns the address of a group: it owns the deed and holds the coins.
func AddressOf(id int64) address { return chain.DerivePkgSubAddr(self, subpath(id)) }

func Count() int64                           { return int64(clubs.Size()) }
func BalanceOf(id int64, who address) int64  { return mustClub(id).token.BalanceOf(who) }
func Supply(id int64) int64                  { return mustClub(id).token.TotalSupply() }
func Coins(id int64) int64                   { return mustClub(id).coins() }
func Worth(id, tokens int64) int64           { return mustClub(id).worth(tokens) }
func Allowance(id int64, a, b address) int64 { return mustClub(id).token.Allowance(a, b) }

// Of returns the id of the last group that owned the application at path, or -1.
func Of(path string) int64 {
	if id, ok := byApp.Get(path).(int64); ok {
		return id
	}
	return -1
}

// Locked returns what an account has locked, and until when.
func Locked(id int64, who address) (amount, since, until int64) {
	if l, _ := locks.Get(mustClub(id).key(who)).(*lock); l != nil {
		return l.amount, l.since, l.until
	}
	return 0, 0, 0
}

// Voted returns "yes", "no" or "".
func Voted(id, n int64, who address) string {
	c := mustClub(id)
	c.proposal(n)
	switch v := votes.Get(c.voteKey(n, who)).(type) {
	case bool:
		if v {
			return "yes"
		}
		return "no"
	}
	return ""
}

// holders counts the accounts that have tokens, locked or not, among the first 300 that have locked all of theirs. Contracts that hold tokens for others count
// as one, other than this one and [Founder].
func (c *club) holders() int64 {
	n := int64(c.token.KnownAccounts())
	for _, a := range []address{lockAddress(c.id), chain.PackageAddress(Founder)} {
		if c.token.BalanceOf(a) > 0 {
			n--
		}
	}
	from, seen := pad(c.id)+" ", 0
	locks.Iterate(from, pad(c.id)+"!", func(key string, _ any) bool {
		if c.token.BalanceOf(address(key[len(from):])) == 0 {
			n++
		}
		seen++
		return seen == 300
	})
	return n
}

// JSON returns a group as a JSON object. floor is what one whole token brings if its holder leaves now, and 0 if there is less than one. waiting is on its way from
// a sale, and floor counts it. holders is left out of [List].
func JSON(id int64) string {
	c := mustClub(id)
	s := c.json()
	return s[:len(s)-1] + `,"holders":` + itoa(c.holders()) + `}`
}

func (c *club) json() string {
	id := c.id
	owns := c.owns()
	operator, listing := address(""), int64(-1)
	if owns {
		operator, listing = deeds.Operator(c.path), nile.ActiveListing(c.path)
	}
	return `{"id":` + itoa(id) + `,"path":` + strconv.Quote(c.path) + `,"name":` + apps.JSONString(c.name) + `,"address":"` + AddressOf(id).String() +
		`","owns":` + strconv.FormatBool(owns) + `,"operator":"` + operator.String() + `","dev":"` + c.dev.String() +
		`","coins":` + itoa(c.coins()) + `,"waiting":` + itoa(nile.ClaimableOf(AddressOf(id))) + `,"supply":` + itoa(c.token.TotalSupply()) +
		`,"born":` + itoa(c.born) + `,"locked":` + itoa(c.token.BalanceOf(lockAddress(id))) +
		`,"devLeft":` + itoa(c.devLeft) + `,"devPart":` + itoa(c.devPart) + `,"devNext":` + itoa(c.devNext) +
		`,"payee":"` + c.payee.String() + `","monthly":` + itoa(c.monthly) + `,"next":` + itoa(c.next) + `,"least":` + itoa(Least(id)) + `,"listing":` + itoa(listing) +
		`,"floor":` + itoa(c.worth(1_000_000)) + `,"day":` + itoa(c.day) + `,"made":` + itoa(c.made) + `,"proposals":` + itoa(c.proposed) +
		`,"height":` + itoa(runtime.ChainHeight()) + `}`
}

// List returns at most limit groups, up to [PageLimit], the newest first, after skipping offset: one JSON object per line.
func List(offset, limit int) string {
	assertPage(offset, limit)
	var out []string
	clubs.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, v.(*club).json())
		return false
	})
	return strings.Join(out, "\n")
}

// Proposals returns at most limit proposals of a group, in the same way.
func Proposals(id int64, offset, limit int) string {
	assertPage(offset, limit)
	c := mustClub(id)
	var out []string
	for n := c.proposed - 1 - int64(offset); n >= 0 && len(out) < limit; n-- {
		p := c.proposal(n)
		out = append(out, `{"n":`+itoa(p.n)+`,"kind":"`+p.kind+`","by":"`+p.by.String()+`","who":"`+p.who.String()+`","amount":`+itoa(p.amount)+
			`,"uri":`+apps.JSONString(p.uri)+`,"sha":`+apps.JSONString(p.sha)+`,"opens":`+itoa(p.opens)+`,"ends":`+itoa(p.ends(c))+`,"ready":`+itoa(p.ready(c))+
			`,"yes":`+itoa(p.yes)+`,"no":`+itoa(p.no)+`,"all":`+itoa(p.all)+`,"passes":`+strconv.FormatBool(p.passes())+`,"state":"`+p.state(c)+`","height":`+itoa(runtime.ChainHeight())+`}`)
	}
	return strings.Join(out, "\n")
}

// Render lists the newest groups, or shows the one whose number is path.
func Render(path string) string {
	if path != "" {
		id, err := strconv.ParseInt(path, 10, 64)
		if err != nil || id < 0 || id >= Count() {
			return "unknown group\n"
		}
		c := mustClub(id)
		state, coming := "owns its application", ", and "+itoa(c.devLeft)+" still to come to the developer, "+itoa(c.devPart)+" a month"
		if !c.owns() {
			state, coming = "has sold its application: holders can take their share out with Leave", ""
		}
		return "# " + sanitize.InlineText(c.name) + "\n\nThis group " + state + ".\n\n- application: " + sanitize.InlineText(c.path) + "\n- address: " + AddressOf(id).String() +
			"\n- coins: " + itoa(c.coins()) + Denom + "\n- tokens: " + itoa(c.token.TotalSupply()) + coming + "\n- one token brings " +
			itoa(c.worth(1_000_000)) + Denom + " to a holder who leaves now\n- budget: " + itoa(c.monthly) + Denom + " a month\n- a day here is " + itoa(c.day) + " blocks, and a month 30 of them\n\nA token is no promise that anybody buys it.\n"
	}
	out := "# Groups\n\nGroups that own an application together. A token is a vote, and a share of the group's coins.\n\n| group | application | coins | one token brings |\n|---|---|---|---|\n"
	clubs.ReverseIterateByOffset(0, RenderLimit, func(_ string, v any) bool {
		c := v.(*club)
		out += "| " + itoa(c.id) + " " + sanitize.TableCell(c.name) + " | " + sanitize.TableCell(c.path) + " | " + itoa(c.coins()) + Denom + " | " + itoa(c.worth(1_000_000)) + Denom + " |\n"
		return false
	})
	return out
}

// --- internals ---

func subpath(id int64) string { return "club/" + itoa(id) }

// lockAddress holds the tokens that are locked. Whoever sends some there by a way around [Transfer] has lost them.
func lockAddress(id int64) address { return chain.DerivePkgSubAddr(self, "locks/"+itoa(id)) }

func (c *club) key(who address) string { return pad(c.id) + " " + who.String() }
func (c *club) voteKey(n int64, who address) string {
	return pad(c.id) + " " + pad(n) + " " + who.String()
}

func (c *club) coins() int64 { return coinio.HeldAt(AddressOf(c.id), Denom) }
func (c *club) owns() bool {
	return deeds.Owner(c.path) == AddressOf(c.id) && deeds.Epoch(c.path) == c.epoch
}

func (c *club) assertOwns() {
	if !c.owns() {
		panic("the group does not own the application any more")
	}
}

func mustClub(id int64) *club {
	if id < 0 || id >= Count() {
		panic("unknown group")
	}
	return clubs.Get(pad(id)).(*club)
}

func (c *club) proposal(n int64) *proposal {
	if n < 0 || n >= c.proposed {
		panic("unknown proposal")
	}
	return proposals.Get(pad(c.id) + " " + pad(n)).(*proposal)
}

// must stops everything: an error of the token does not do that by itself.
func must(err error) {
	if err != nil {
		panic(err.Error())
	}
}

func positive(n int64) int64 {
	if n <= 0 {
		panic("the amount must be positive")
	}
	return n
}

func assertAddress(a address) {
	if !a.IsValid() || string(a) != strings.ToLower(string(a)) {
		panic("not an address")
	}
}

// assertReceiver keeps tokens from places that nobody could ever send them from.
func assertReceiver(c *club, to address) {
	assertAddress(to)
	if to == AddressOf(c.id) || to == lockAddress(c.id) || to == chain.PackageAddress(self) || to == chain.PackageAddress(c.path) || to == chain.PackageAddress(Founder) {
		panic("tokens sent there would be lost")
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

func assertPage(offset, limit int) {
	if offset < 0 || limit < 1 || limit > PageLimit {
		panic("offset must not be negative and limit must be 1.." + strconv.Itoa(PageLimit))
	}
}

// mulDiv returns a*b/c, cut off, for a, b >= 0 and b <= c or a <= c: so the result fits.
func mulDiv(a, b, c int64) int64 {
	if a < 0 || b < 0 || c <= 0 || a > c && b > c {
		panic("out of range")
	}
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	q, _ := bits.Div64(hi, lo, uint64(c))
	return int64(q)
}

func itoa(n int64) string { return strconv.FormatInt(n, 10) }

// pad makes numbers sort in order as tree keys.
func pad(n int64) string {
	s := itoa(n)
	return strings.Repeat("0", 19-len(s)) + s
}
