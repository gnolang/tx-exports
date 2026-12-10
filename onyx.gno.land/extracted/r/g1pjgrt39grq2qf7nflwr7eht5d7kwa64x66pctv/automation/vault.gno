package automation

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/g1pjgrt39grq2qf7nflwr7eht5d7kwa64x66pctv/automation_sdk"
)

const denom = "ugnot"
const pageSize int64 = 32

type policy struct {
	owner, recipient, keeper  address
	amount, max, total        int64
	interval, expires, next   int64
	vault, spent, nonce       int64
	paused, cancelled        bool
	audit                     []execution
}

type execution struct {
	nonce, amount, at, height int64
	by                       address
}

var policies = make(map[int64]*policy)
var lastID int64

// Authorize records a signed policy. Funds arrive through Deposit separately.
func Authorize(cur realm, recipient, keeper address, amount, max, total, interval, first, expires int64) int64 {
	sender := direct(cur, false)
	now := time.Now().Unix()
	if first == 0 {
		first = now
	}
	if !recipient.IsValid() || !keeper.IsValid() || recipient == cur.Address() ||
		!automation_sdk.Validate(amount, max, total, interval, first, expires) ||
		expires <= now {
		panic("invalid payment policy")
	}
	lastID++
	policies[lastID] = &policy{
		owner: sender, recipient: recipient, keeper: keeper,
		amount: amount, max: max, total: total, interval: interval,
		expires: expires, next: first, nonce: 1,
	}
	return lastID
}

// Deposit credits exactly the ugnot received by a direct MsgCall from the owner.
func Deposit(cur realm, id int64) {
	p := owned(id, direct(cur, true))
	if p.cancelled {
		panic("policy cancelled")
	}
	coins := unsafe.OriginSend()
	if len(coins) != 1 || coins[0].Denom != denom || coins[0].Amount <= 0 {
		panic("deposit must contain only positive ugnot")
	}
	value := coins[0].Amount
	if value > p.total-p.spent-p.vault {
		panic("deposit exceeds remaining lifetime budget")
	}
	p.vault += value
}

func Withdraw(cur realm, id, amount int64) {
	p := owned(id, direct(cur, false))
	if amount <= 0 || amount > p.vault {
		panic("invalid withdrawal")
	}
	p.vault -= amount
	pay(cur, p.owner, amount)
}

func SetPaused(cur realm, id int64, paused bool) {
	p := owned(id, direct(cur, false))
	if p.cancelled {
		panic("policy cancelled")
	}
	p.paused = paused
}

func Cancel(cur realm, id int64) {
	p := owned(id, direct(cur, false))
	p.cancelled = true
}

// Execute uses the stored amount and recipient. Each nonce can settle once.
func Execute(cur realm, id, nonce int64) {
	sender := direct(cur, false)
	p := requirePolicy(id)
	now := time.Now().Unix()
	if problem := authorizeExecution(p, sender, nonce, now); problem != "" {
		panic(problem)
	}
	p.vault -= p.amount
	p.spent += p.amount
	p.nonce++
	p.next = now + p.interval
	p.audit = append(p.audit, execution{nonce, p.amount, now, runtime.ChainHeight(), sender})
	pay(cur, p.recipient, p.amount)
}

func authorizeExecution(p *policy, sender address, nonce, now int64) string {
	switch {
	case sender != p.keeper:
		return "keeper not authorized"
	case p.cancelled || p.paused || now >= p.expires:
		return "policy inactive"
	case nonce != p.nonce:
		return "invalid execution nonce"
	case now < p.next:
		return "payment not due"
	case !automation_sdk.CanPay(p.amount, p.max, p.total, p.spent, p.vault):
		return "spending limit or vault balance exceeded"
	}
	return ""
}

func direct(cur realm, deposit bool) address {
	previous := cur.Previous()
	if !previous.IsUserCall() {
		panic("direct wallet call required")
	}
	if !deposit && len(unsafe.OriginSend()) != 0 {
		panic("attached coins require Deposit")
	}
	return previous.Address()
}

func owned(id int64, sender address) *policy {
	p := requirePolicy(id)
	if sender != p.owner {
		panic("policy owner required")
	}
	return p
}

func requirePolicy(id int64) *policy {
	p := policies[id]
	if p == nil {
		panic("policy not found")
	}
	return p
}

func pay(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin(denom, amount)))
}

// Render provides bounded, public machine-readable views of policies and payments.
func Render(path string) string {
	if path == "" {
		return "# ChainLens Automation\n\nSigned policies, GNOT budgets, and a public execution audit."
	}
	parts := strings.Split(path, "/")
	if len(parts) < 2 {
		return ""
	}
	id, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil || id < 0 {
		return ""
	}
	switch parts[0] {
	case "scan":
		if len(parts) != 2 || id >= lastID {
			return ""
		}
		lines := []string{}
		for offset := int64(1); offset <= pageSize && offset <= lastID-id; offset++ {
			current := id + offset
			lines = append(lines, policyLine(current, policies[current]))
		}
		return strings.Join(lines, "\n")
	case "policy":
		if p := policies[id]; p != nil && len(parts) == 2 {
			return policyLine(id, p)
		}
	case "audit":
		p := policies[id]
		if p == nil || len(parts) != 3 {
			return ""
		}
		start, err := strconv.ParseInt(parts[2], 10, 64)
		if err != nil || start < 0 || start >= int64(len(p.audit)) {
			return ""
		}
		lines := []string{}
		for offset := int64(0); offset < pageSize && offset < int64(len(p.audit))-start; offset++ {
			a := p.audit[start+offset]
			lines = append(lines, strings.Join([]string{
				itoa(a.nonce), itoa(a.amount), itoa(a.at), itoa(a.height), string(a.by),
			}, "|"))
		}
		return strings.Join(lines, "\n")
	}
	return ""
}

func policyLine(id int64, p *policy) string {
	return strings.Join([]string{
		itoa(id), string(p.owner), string(p.recipient), string(p.keeper),
		itoa(p.amount), itoa(p.max), itoa(p.total), itoa(p.interval),
		itoa(p.expires), itoa(p.next), itoa(p.vault), itoa(p.spent), itoa(p.nonce),
		strconv.FormatBool(p.paused), strconv.FormatBool(p.cancelled),
	}, "|")
}

func itoa(value int64) string { return strconv.FormatInt(value, 10) }
