// Package tollbooth is TavernPay: the agent commerce OS — pay-per-call tollbooths for AI agents.
//
// Sellers register an API/tool endpoint with a price in ugnot. Agents pay
// per call on-chain; every payment mints a public receipt in the registry.
// Agent owners set spending policies (per-call cap, approval threshold):
// calls at or under the threshold settle instantly to the seller, calls
// above it are held in the realm until the human owner approves (release
// to seller) or rejects (refund to agent). Agents can pay, never approve
// their own over-threshold spend.
package tollbooth

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/ufmt/v0"
)

type Toll struct {
	ID        int
	Seller    address
	Name      string
	Endpoint  string
	Price     int64 // ugnot per call
	Active    bool
	Calls     int
	Earned    int64 // ugnot settled to seller
	CreatedAt time.Time
}

type Policy struct {
	Owner        address
	Agent        address
	PerCallCap   int64 // ugnot, 0 = no cap
	ApproveAbove int64 // ugnot, 0 = never require approval
	Spent        int64 // ugnot settled + held
	Calls        int
	DailyCap     int64 // ugnot per day, 0 = no cap
	SpentToday   int64
	Day          int64 // unix day of SpentToday
	Balance      int64 // ugnot funded by owner, held in realm for agent
}

type Receipt struct {
	ID          int
	TollID      int
	Payer       address
	Seller      address
	Amount      int64
	RequestHash string
	Status      string // settled | pending | rejected
	CreatedAt   time.Time
	FromBalance bool
}

var (
	tolls    avl.Tree // id -> *Toll
	policies avl.Tree // agent address string -> *Policy
	receipts avl.Tree // id -> *Receipt
	tollSeq  int
	rcptSeq  int
)

// RegisterToll creates a pay-per-call toll. Caller is the seller.
func RegisterToll(cur realm, name, endpoint string, priceUgnot int64) int {
	require(strings.TrimSpace(name) != "", "name required")
	require(strings.TrimSpace(endpoint) != "", "endpoint required")
	require(priceUgnot > 0, "price must be positive")
	tollSeq++
	t := &Toll{
		ID: tollSeq, Seller: cur.Previous().Address(), Name: name,
		Endpoint: endpoint, Price: priceUgnot, Active: true, CreatedAt: time.Now(),
	}
	tolls.Set(strconv.Itoa(t.ID), t)
	return t.ID
}

// SetActive lets the seller pause/resume a toll.
func SetActive(cur realm, tollID int, active bool) {
	t := mustToll(tollID)
	require(cur.Previous().Address() == t.Seller, "only seller")
	t.Active = active
}

// SetPolicy sets the human owner's spending policy for an agent address.
func SetPolicy(cur realm, agent address, perCallCap, approveAbove, dailyCap int64) {
	require(perCallCap >= 0 && approveAbove >= 0 && dailyCap >= 0, "limits cannot be negative")
	owner := cur.Previous().Address()
	key := string(agent)
	if existing := policies.Get(key); existing != nil {
		p := existing.(*Policy)
		require(p.Owner == owner, "policy owned by another human")
		p.PerCallCap = perCallCap
		p.ApproveAbove = approveAbove
		p.DailyCap = dailyCap
		return
	}
	policies.Set(key, &Policy{Owner: owner, Agent: agent, PerCallCap: perCallCap, ApproveAbove: approveAbove, DailyCap: dailyCap})
}

// PayCall pays exactly the toll price (attach -send <price>ugnot).
// Under the approval threshold it settles to the seller immediately.
// Above it, funds are held pending the human owner's decision.
func PayCall(cur realm, tollID int, requestHash string) int {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	t := mustToll(tollID)
	require(t.Active, "toll inactive")
	require(strings.TrimSpace(requestHash) != "", "requestHash required")
	payer := cur.Previous().Address()
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount == t.Price,
		"send exactly the toll price in ugnot")

	var pol *Policy
	if v := policies.Get(string(payer)); v != nil {
		pol = v.(*Policy)
		if pol.PerCallCap > 0 {
			require(t.Price <= pol.PerCallCap, "per-call cap exceeded")
		}
		checkDaily(pol, t.Price)
	}

	rcptSeq++
	r := &Receipt{
		ID: rcptSeq, TollID: tollID, Payer: payer, Seller: t.Seller,
		Amount: t.Price, RequestHash: requestHash, CreatedAt: time.Now(),
	}
	t.Calls++
	if pol != nil {
		pol.Calls++
		pol.Spent += t.Price
		pol.SpentToday += t.Price
	}
	if pol != nil && pol.ApproveAbove > 0 && t.Price > pol.ApproveAbove {
		r.Status = "pending" // held in realm until human decides
	} else {
		r.Status = "settled"
		t.Earned += t.Price
		send(cur, t.Seller, t.Price)
	}
	receipts.Set(strconv.Itoa(r.ID), r)
	return r.ID
}

// FundAgent: owner deposits ugnot into the agent wallet held by the realm.
func FundAgent(cur realm, agent address) {
	if !cur.Previous().IsUserCall() {
		panic("only user-call (maketx call) accepted")
	}
	pol := mustPolicy(agent)
	require(cur.Previous().Address() == pol.Owner, "only owner funds agent")
	sent := unsafe.OriginSend()
	require(len(sent) == 1 && sent[0].Denom == "ugnot" && sent[0].Amount > 0, "send ugnot to fund")
	pol.Balance += sent[0].Amount
}

// PayFromBalance: agent pays a toll from its funded wallet, no attached coins.
// Same caps and human-approval escrow as PayCall.
func PayFromBalance(cur realm, tollID int, requestHash string) int {
	t := mustToll(tollID)
	require(t.Active, "toll inactive")
	require(strings.TrimSpace(requestHash) != "", "requestHash required")
	payer := cur.Previous().Address()
	pol := mustPolicy(payer)
	require(pol.Balance >= t.Price, "insufficient agent balance")
	if pol.PerCallCap > 0 {
		require(t.Price <= pol.PerCallCap, "per-call cap exceeded")
	}
	checkDaily(pol, t.Price)
	pol.Balance -= t.Price
	rcptSeq++
	r := &Receipt{ID: rcptSeq, TollID: tollID, Payer: payer, Seller: t.Seller, Amount: t.Price, RequestHash: requestHash, CreatedAt: time.Now(), FromBalance: true}
	t.Calls++
	pol.Calls++
	pol.Spent += t.Price
	pol.SpentToday += t.Price
	if pol.ApproveAbove > 0 && t.Price > pol.ApproveAbove {
		r.Status = "pending"
	} else {
		r.Status = "settled"
		t.Earned += t.Price
		send(cur, t.Seller, t.Price)
	}
	receipts.Set(strconv.Itoa(r.ID), r)
	return r.ID
}

// WithdrawAgentFunds: owner pulls unspent agent balance back. Agent cannot.
func WithdrawAgentFunds(cur realm, agent address, amount int64) {
	pol := mustPolicy(agent)
	require(cur.Previous().Address() == pol.Owner, "only owner withdraws")
	require(amount > 0 && amount <= pol.Balance, "invalid amount")
	pol.Balance -= amount
	send(cur, pol.Owner, amount)
}

func checkDaily(pol *Policy, price int64) {
	day := time.Now().Unix() / 86400
	if pol.Day != day {
		pol.Day = day
		pol.SpentToday = 0
	}
	if pol.DailyCap > 0 {
		require(pol.SpentToday+price <= pol.DailyCap, "daily cap exceeded")
	}
}

// ApproveCall releases a held payment to the seller. Human owner only:
// the payer (agent) can never approve its own spend.
func ApproveCall(cur realm, receiptID int) {
	r := mustReceipt(receiptID)
	require(r.Status == "pending", "receipt not pending")
	caller := cur.Previous().Address()
	require(caller != r.Payer, "agent cannot approve own spend")
	pol := mustPolicy(r.Payer)
	require(caller == pol.Owner, "only policy owner can approve")
	r.Status = "settled"
	t := mustToll(r.TollID)
	t.Earned += r.Amount
	send(cur, r.Seller, r.Amount)
}

// RejectCall refunds a held payment to the payer. Human owner only.
func RejectCall(cur realm, receiptID int) {
	r := mustReceipt(receiptID)
	require(r.Status == "pending", "receipt not pending")
	caller := cur.Previous().Address()
	require(caller != r.Payer, "agent cannot reject own spend")
	pol := mustPolicy(r.Payer)
	require(caller == pol.Owner, "only policy owner can reject")
	r.Status = "rejected"
	pol.Spent -= r.Amount
	if r.FromBalance {
		pol.Balance += r.Amount // refund to agent wallet, stays under owner control
	} else {
		send(cur, r.Payer, r.Amount)
	}
}

func send(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

func mustToll(id int) *Toll {
	v := tolls.Get(strconv.Itoa(id))
	require(v != nil, "unknown toll")
	return v.(*Toll)
}

func mustReceipt(id int) *Receipt {
	v := receipts.Get(strconv.Itoa(id))
	require(v != nil, "unknown receipt")
	return v.(*Receipt)
}

func mustPolicy(agent address) *Policy {
	v := policies.Get(string(agent))
	require(v != nil, "no policy for payer")
	return v.(*Policy)
}

func require(ok bool, msg string) {
	if !ok {
		panic(msg)
	}
}

// Render is the public registry board.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# TavernPay — Agent Commerce OS\n\nAgents pay per API call. Humans set the limits. Every payment is a public receipt.\n\n")
	b.WriteString(ufmt.Sprintf("Tolls: %d · Receipts: %d\n\n## Tolls\n\n", tolls.Size(), receipts.Size()))
	if tolls.Size() == 0 {
		b.WriteString("_No tolls yet. Register one with RegisterToll._\n")
	}
	tolls.Iterate("", "", func(key string, value any) bool {
		t := value.(*Toll)
		b.WriteString(ufmt.Sprintf("- **#%d %s** — %dugnot/call · %s · seller %s · calls %d · earned %dugnot · active %v\n",
			t.ID, t.Name, t.Price, t.Endpoint, t.Seller, t.Calls, t.Earned, t.Active))
		return false
	})
	b.WriteString("\n## Receipts\n\n")
	if receipts.Size() == 0 {
		b.WriteString("_No receipts yet._\n")
	}
	receipts.ReverseIterateByOffset(0, 20, func(key string, value any) bool {
		r := value.(*Receipt)
		b.WriteString(ufmt.Sprintf("- **R%d** toll #%d · %dugnot · %s · payer %s → seller %s · req %s\n",
			r.ID, r.TollID, r.Amount, r.Status, r.Payer, r.Seller, r.RequestHash))
		return false
	})
	b.WriteString("\n## Pending human approvals\n\n")
	pending := 0
	receipts.Iterate("", "", func(key string, value any) bool {
		r := value.(*Receipt)
		if r.Status == "pending" {
			pending++
			b.WriteString(ufmt.Sprintf("- **R%d** %dugnot held — owner: ApproveCall(%d) or RejectCall(%d)\n", r.ID, r.Amount, r.ID, r.ID))
		}
		return false
	})
	if pending == 0 {
		b.WriteString("_None._\n")
	}
	return b.String()
}
