package raris

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

const (
	denom            = "ugnot"
	moneyMax   int64 = 1_000_000_000_000
	maxPrice   int64 = 1_000_000_000
	maxUnits   int64 = 1_000_000
	daySeconds int64 = 86_400
)

type policy struct {
	allocation    int64
	daily         int64
	research      int64
	approval      int64
	maxRisk       int64
	minConfidence int64
}

type vault struct {
	balance            int64
	wrapped            int64
	day                int64
	dailySpent         int64
	limits             policy
	agent              address
	paused             bool
	allowed            map[string]bool
	evidencePublishers map[string]address
	positions          map[string]int64
	allocated          map[string]int64
	strategyIDs        []string
	runIDs             []int64
	orderIDs           []int64
}

var vaults = make(map[address]*vault)

// TreasuryAddress returns the realm address that holds treasury funds.
func TreasuryAddress() address {
	return unsafe.CurrentRealm().Address()
}

func number(n int64) string {
	return strconv.FormatInt(n, 10)
}

func caller(cur realm) address {
	from := cur.Previous()
	if !from.IsUserCall() || from.Address() == "" {
		panic("a direct wallet call is required")
	}
	return from.Address()
}

func noCoins(cur realm) address {
	who := caller(cur)
	if len(unsafe.OriginSend()) != 0 {
		panic("this call does not accept coins")
	}
	return who
}

func payment(cur realm) (address, int64) {
	who := caller(cur)
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != denom || !validMoney(coins[0].Amount) {
		panic("send a positive ugnot payment within the amount limit")
	}
	return who, coins[0].Amount
}

func validMoney(n int64) bool {
	return n > 0 && n <= moneyMax
}

func getVault(owner address) *vault {
	v := vaults[owner]
	if v == nil {
		panic("open a treasury first")
	}
	return v
}

func active(v *vault) {
	if v.paused {
		panic("treasury is paused")
	}
}

func authorize(v *vault, owner, signer address) {
	if signer != owner && signer != v.agent {
		panic("treasury owner or agent required")
	}
	active(v)
}

// Open creates a treasury with explicit limits in ugnot. Approval is an upper
// bound on unsupervised allocation by a delegated agent. Zero requires approval
// for all agent buys.
func Open(cur realm, allocation, daily, research, approval, maxRisk, minConfidence int64) {
	owner := noCoins(cur)
	if vaults[owner] != nil {
		panic("treasury already exists")
	}
	vaults[owner] = &vault{
		limits:             newPolicy(allocation, daily, research, approval, maxRisk, minConfidence),
		allowed:            make(map[string]bool),
		positions:          make(map[string]int64),
		allocated:          make(map[string]int64),
		evidencePublishers: make(map[string]address),
	}
	chain.Emit("TreasuryOpened", "owner", string(owner))
}

func newPolicy(allocation, daily, research, approval, maxRisk, minConfidence int64) policy {
	if !validMoney(daily) || !validMoney(allocation) || !validMoney(research) ||
		allocation > daily || research > daily || approval < 0 || approval > allocation ||
		maxRisk < 0 || maxRisk > 100 || minConfidence < 0 || minConfidence > 100 {
		panic("invalid treasury policy")
	}
	return policy{allocation, daily, research, approval, maxRisk, minConfidence}
}

func SetPolicy(cur realm, allocation, daily, research, approval, maxRisk, minConfidence int64) {
	owner := noCoins(cur)
	v := getVault(owner)
	v.limits = newPolicy(allocation, daily, research, approval, maxRisk, minConfidence)
	chain.Emit("PolicyUpdated", "owner", string(owner))
}

func SetAgent(cur realm, agent address) {
	owner := noCoins(cur)
	getVault(owner).agent = agent
	chain.Emit("AgentUpdated", "owner", string(owner), "agent", string(agent))
}

func Pause(cur realm, paused bool) {
	owner := noCoins(cur)
	getVault(owner).paused = paused
	chain.Emit("PauseUpdated", "owner", string(owner), "paused", strconv.FormatBool(paused))
}

func Allow(cur realm, id string, allowed bool) {
	owner := noCoins(cur)
	getStrategy(id)
	v := getVault(owner)
	if _, exists := v.allowed[id]; !exists {
		v.strategyIDs = append(v.strategyIDs, id)
	}
	v.allowed[id] = allowed
	chain.Emit("AllowlistUpdated", "owner", string(owner), "strategy", id, "allowed", strconv.FormatBool(allowed))
}

func Deposit(cur realm) {
	owner, amount := payment(cur)
	v := getVault(owner)
	if amount > moneyMax-v.balance {
		panic("treasury balance limit")
	}
	v.balance += amount
	chain.Emit("Deposited", "owner", string(owner), "ugnot", number(amount))
}

func Withdraw(cur realm, amount int64) {
	owner := noCoins(cur)
	v := getVault(owner)
	if !validMoney(amount) || amount > v.balance {
		panic("insufficient treasury balance")
	}
	v.balance -= amount
	send(0, cur, owner, amount)
	chain.Emit("Withdrawn", "owner", string(owner), "ugnot", number(amount))
}

func send(_ int, rlm realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, rlm)
	b.SendCoins(rlm.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

func spendToday(v *vault, now int64) int64 {
	if v.day == now/daySeconds {
		return v.dailySpent
	}
	return 0
}

func dailyHeadroom(v *vault, at int64) int64 {
	ceiling := v.limits.daily - spendToday(v, at)
	if ceiling < 0 {
		return 0
	}
	return ceiling
}

func available(v *vault, now int64) int64 {
	return minimum(v.balance, dailyHeadroom(v, now))
}

func debit(v *vault, amount, now int64) {
	if !validMoney(amount) || amount > available(v, now) {
		panic("treasury balance or daily limit exceeded")
	}
	chargeDay(v, amount, now)
	v.balance -= amount
}

func chargeDay(v *vault, amount, at int64) {
	v.dailySpent = spendToday(v, at) + amount
	v.day = at / daySeconds
}

func minimum(amount int64, limits ...int64) int64 {
	for _, limit := range limits {
		if limit < amount {
			amount = limit
		}
	}
	return amount
}

func now() int64 {
	return time.Now().Unix()
}
