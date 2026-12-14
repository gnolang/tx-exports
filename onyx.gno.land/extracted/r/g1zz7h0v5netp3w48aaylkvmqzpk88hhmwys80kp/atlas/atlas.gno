// Atlas is a single-asset, overcollateralized credit pool for Onyx.
// All quantities are ugnot except share units and Unix timestamps.
package atlas

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"math/bits"
	"strconv"
	"strings"
	"time"
)

const (
	minimum int64 = 10000
	limit   int64 = 1000000000000
	scale   int64 = 1000000
	term    int64 = 604800
)

type position struct {
	staked, shares, debt, due int64
	prev, next                address
}

type market struct {
	stake, supply, debt, shares, revision int64
	first, last                           address
	book                                  map[address]*position
}

var pool = market{book: make(map[address]*position)}

func check(ok bool, why string) {
	if !ok {
		panic(why)
	}
}

func num(n int64) string { return strconv.FormatInt(n, 10) }

// Use the full 128-bit product. Rounding favors the pool on entry and exit.
func ratio(a, b, d int64, up bool) int64 {
	hi, lo := bits.Mul64(uint64(a), uint64(b))
	v, r := bits.Div64(hi, lo, uint64(d))
	if up && r != 0 {
		v++
	}
	check(v <= uint64(limit*scale), "share overflow")
	return int64(v)
}

func (m *market) claim(p *position) int64 {
	if p.shares == 0 {
		return 0
	}
	return ratio(p.shares, m.supply, m.shares, false)
}

// The first draw fixes maturity. Topping up never extends a term.
// A linked queue lets anyone settle the oldest expired loan in constant work.
func (m *market) enqueue(who address, p *position, now int64) {
	p.due = now + term
	p.prev = m.last
	if m.last != "" {
		m.book[m.last].next = who
	} else {
		m.first = who
	}
	m.last = who
}

func (m *market) clear(p *position) {
	if p.prev != "" {
		m.book[p.prev].next = p.next
	} else {
		m.first = p.next
	}
	if p.next != "" {
		m.book[p.next].prev = p.prev
	} else {
		m.last = p.prev
	}
	p.prev, p.next, p.due = "", "", 0
}

func (m *market) apply(who address, op string, amount, revision, now int64) int64 {
	check(revision == m.revision, "market changed, review again")
	check(amount > 0 && amount <= limit, "invalid amount")
	if op == "stake" || op == "lend" || op == "borrow" {
		check(amount >= minimum, "minimum is 0.01 GNOT")
	}
	if op == "settle" {
		check(m.first != "", "no loans")
		who = m.first
	}
	p := m.book[who]
	if p == nil {
		p = &position{}
	}
	payout := int64(0)
	switch op {
	case "stake":
		check(m.stake+amount <= limit, "stake cap reached")
		p.staked += amount
		m.stake += amount
	case "unstake":
		check(amount <= p.staked-2*p.debt, "insufficient free stake")
		p.staked -= amount
		m.stake -= amount
		payout = amount
	case "lend":
		check(m.supply+amount <= limit, "supply cap reached")
		units := amount * scale
		if m.supply > 0 {
			units = ratio(amount, m.shares, m.supply, false)
			check(units >= amount, "deposit precision too low")
		}
		p.shares += units
		m.shares += units
		m.supply += amount
	case "withdraw":
		owned := m.claim(p)
		check(amount <= owned, "insufficient supply")
		check(amount <= m.supply-m.debt, "insufficient liquidity")
		units := p.shares
		if amount < owned {
			units = ratio(amount, m.shares, m.supply, true)
			check(units < p.shares, "withdraw full position")
		}
		p.shares -= units
		m.shares -= units
		m.supply -= amount
		payout = amount
	case "borrow":
		check(p.due == 0 || now < p.due, "loan matured")
		check(amount <= p.staked/2-p.debt, "insufficient collateral")
		check(amount <= m.supply-m.debt, "insufficient liquidity")
		fee := (amount + 99) / 100
		check(m.supply+fee <= limit, "supply cap reached")
		if p.debt == 0 {
			m.enqueue(who, p, now)
		}
		p.debt += amount
		m.debt += amount
		m.supply += fee
		payout = amount - fee
	case "repay", "settle":
		if op == "settle" {
			check(p.due > 0 && now >= p.due && amount == p.debt, "loan not ready for settlement")
			p.staked -= amount
			m.stake -= amount
		}
		check(amount <= p.debt, "repayment exceeds debt")
		p.debt -= amount
		m.debt -= amount
		if p.debt == 0 {
			m.clear(p)
		}
	default:
		panic("unknown operation")
	}
	if p.staked == 0 && p.shares == 0 {
		delete(m.book, who)
	} else {
		m.book[who] = p
	}
	check(m.debt >= 0 && m.supply >= m.debt && p.staked >= 2*p.debt && m.stake >= 2*m.debt, "reserve mismatch")
	check((m.shares == 0) == (m.supply == 0) && (m.first == "") == (m.debt == 0), "ledger mismatch")
	m.revision++
	return payout
}

// Execute accepts stake, unstake, lend, withdraw, borrow, repay or settle.
// Only stake, lend and repay require an exact attached payment in ugnot.
// Settle takes the oldest overdue loan's exact debt. It never pays the caller.
func Execute(cur realm, op string, amount, revision int64) string {
	runtime.AssertOriginCall()
	check(runtime.ChainID() == "onyx-1", "Onyx testnet only")
	who := cur.Previous().Address()
	sent := unsafe.OriginSend()
	if op == "stake" || op == "lend" || op == "repay" {
		check(len(sent) == 1 && sent.AmountOf("ugnot") == amount, "attach exact ugnot")
	} else {
		check(len(sent) == 0, "no payment expected")
	}
	payout := pool.apply(who, op, amount, revision, time.Now().Unix())
	bank := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	if payout > 0 {
		bank.SendCoins(cur.Address(), who, chain.Coins{chain.NewCoin("ugnot", payout)})
	}
	check(bank.GetCoin(cur.Address(), "ugnot") >= pool.stake+pool.supply-pool.debt, "backing mismatch")
	return op + " confirmed at revision " + num(pool.revision)
}

func (m *market) snapshot(who address, now int64) string {
	p := m.book[who]
	if p == nil {
		p = &position{}
	}
	head := m.book[m.first]
	if head == nil {
		head = &position{}
	}
	return "{" + `"revision":"` + num(m.revision) + `","poolStake":"` + num(m.stake) + `","poolSupply":"` + num(m.supply) + `","poolDebt":"` + num(m.debt) + `","shares":"` + num(p.shares) + `","totalShares":"` + num(m.shares) + `","staked":"` + num(p.staked) + `","supplied":"` + num(m.claim(p)) + `","debt":"` + num(p.debt) + `","due":"` + num(p.due) + `","now":"` + num(now) + `","headDue":"` + num(head.due) + `","headDebt":"` + num(head.debt) + `"}`
}

func coins(n int64) string {
	s := num(n / scale)
	if n%scale != 0 {
		s += "." + strings.TrimRight(num(scale + n%scale)[1:], "0")
	}
	return s + " GNOT"
}

func Render(path string) string {
	path = strings.TrimPrefix(path, "/")
	if path == "state" {
		return pool.snapshot("", time.Now().Unix())
	}
	if strings.HasPrefix(path, "state/") && len(path) == 46 {
		return pool.snapshot(address(path[6:]), time.Now().Unix())
	}
	header := "# Atlas\n\n**Onyx testnet** · Native GNOT credit market · Revision " + num(pool.revision) + "\n\n"
	stats := "| Market | Test GNOT |\n|---|---:|\n| Staked collateral | " + coins(pool.stake) + " |\n| Supplied | " + coins(pool.supply) + " |\n| Borrowed | " + coins(pool.debt) + " |\n| Available to withdraw | " + coins(pool.supply-pool.debt) + " |\n\n"
	guide := "## How it works\n\nLend test GNOT to earn a share of origination fees. Stake collateral to borrow up to half its value. A one-time 1% fee comes out of each draw. Staking locks collateral and earns no validator rewards.\n\nRepay within seven days of the first draw. Once due, anyone can settle the oldest loan from its collateral, one for one. Supplier withdrawals depend on available cash.\n\n"
	actions := "## Use the realm\n\nCall `Execute` with the operation, amount in ugnot and current revision. One GNOT is 1,000,000 ugnot. Attach the exact amount for `lend`, `stake` and `repay`. Attach nothing for `withdraw`, `unstake`, `borrow` and `settle`. Minimum stake, supply or draw is 0.01 GNOT. Read `state/<wallet address>` for your balances.\n\n"
	if pool.first != "" && pool.book[pool.first].due <= time.Now().Unix() {
		actions += "Oldest loan due. Call `settle` with " + num(pool.book[pool.first].debt) + " ugnot as the amount.\n\n"
	}
	return header + stats + guide + actions + "Experimental software. Test tokens only. [Source](https://github.com/siyaind/Atlas) · [Separate simulated demo](https://atlas-liquidity.vercel.app/)\n"
}
