// Package pqvault holds ugnot per pqid identity and releases it only with a
// post-quantum signature checked by gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid.
//
// Anyone may deposit to any active identity, address-bound or standalone. A
// withdrawal names the identity, the recipient, the amount and a deadline;
// anyone may submit it, but it goes through only if pqid.Authorize accepts a
// signature by the identity's current SLH-DSA key over exactly that
// recipient and amount. An account key alone cannot move the funds.
//
// Revoking an identity, or losing its key, strands its balance here for good.
// Coins sent to the realm address other than through Deposit are not
// credited to anyone.
package pqvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/g1y0pgzt825nwc95prvkn4plmmcx6uzh9kj09aj4/pqid"
)

const denom = "ugnot"

const maxInt64 = int64(^uint64(0) >> 1)

var (
	selfPath string
	selfAddr address
	balances *avl.Tree // pqid identity ID -> int64 (ugnot)

	totalHeld, totalDeposited, totalWithdrawn int64
	nDeposits, nWithdrawals                   int
)

func init(cur realm) {
	selfPath = cur.PkgPath()
	selfAddr = cur.Address()
	balances = avl.NewTree()
	// The history ring is made here, so the deployer pays its storage, not
	// the first depositor.
	first := &cell{}
	c := first
	for i := 1; i < maxHistory; i++ {
		c.next = &cell{}
		c = c.next
	}
	c.next = first
	lastEntry = c
}

// Deposit credits the ugnot sent with this call to identity id, which must
// be active in pqid (otherwise the coins could never be withdrawn). Anyone
// may fund any identity. It must be a direct user call (maketx call -send):
// the coins of a transaction go to the realm it calls first, so through an
// intermediate realm they would not arrive here.
func Deposit(cur realm, id string) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("pqvault: Deposit must be a direct user call (maketx call -send)")
	}
	if !pqid.IsActive(id) {
		panic("pqvault: " + quote(id) + " is not an active pqid identity")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount <= 0 {
		panic("pqvault: send a positive amount of " + denom + " and nothing else")
	}
	amount := sent[0].Amount
	bal := balanceOf(id)
	if bal > maxInt64-amount || totalHeld > maxInt64-amount || totalDeposited > maxInt64-amount {
		panic("pqvault: balance overflow")
	}
	balances.Set(id, bal+amount)
	totalHeld += amount
	totalDeposited += amount
	nDeposits++
	logEntry("deposit", id, caller.Address(), amount, "", 0)
	chain.Emit("PQDeposit", "id", id, "from", string(caller.Address()), "amount", strconv.FormatInt(amount, 10)+denom)
}

// Withdraw sends amount ugnot from the balance of identity id to the address
// to. sig is a signature by the identity's current post-quantum key over the
// message returned by DigestWithdraw(id, to, amount, deadline). Anyone may
// submit it.
func Withdraw(cur realm, id string, to address, amount int64, deadline int64, sig []byte) {
	payload := withdrawPayload(to, amount)
	bal := balanceOf(id)
	if amount > bal {
		panic("pqvault: amount exceeds the balance of " + quote(id) + " (" + strconv.FormatInt(bal, 10) + denom + ")")
	}

	// Panics, and so aborts the whole transaction, unless the identity's
	// key signed this payload for this realm at its current nonce here.
	nonce, epoch, key := pqid.Authorize(cross(cur), id, deadline, payload, sig)

	// Update state before moving coins.
	if bal == amount {
		balances.Remove(id)
	} else {
		balances.Set(id, bal-amount)
	}
	totalHeld -= amount
	totalWithdrawn += amount
	nWithdrawals++
	logEntry("withdraw", id, to, amount, key, nonce)
	chain.Emit("PQWithdraw", "id", id, "to", string(to),
		"amount", strconv.FormatInt(amount, 10)+denom, "key", key, "nonce", strconv.FormatUint(nonce, 10),
		"epoch", strconv.FormatUint(epoch, 10))

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin(denom, amount)})
}

// DigestWithdraw returns, base64-encoded, the message the identity's key
// must sign (context pqid.Context) for Withdraw(id, to, amount, deadline).
func DigestWithdraw(id string, to address, amount int64, deadline int64) string {
	return pqid.DigestAuthorize(selfPath, id, deadline, withdrawPayload(to, amount))
}

// BalanceOf returns the ugnot held for identity id.
func BalanceOf(id string) int64 { return balanceOf(id) }

// withdrawPayload validates the arguments and returns the payload that is
// signed: "withdraw|<to>|<amount>ugnot". to is a canonical bech32 address and
// amount a decimal integer, neither of which can contain "|", and pqid
// length-prefixes the whole payload, so the encoding is unambiguous. The
// identity is not repeated: pqid signs it in its own field.
func withdrawPayload(to address, amount int64) string {
	checkAddress("recipient", to)
	if to == selfAddr {
		// The coins would stay here while the books say they left.
		panic("pqvault: cannot withdraw to the vault's own address")
	}
	if amount <= 0 {
		panic("pqvault: amount must be positive")
	}
	return "withdraw|" + string(to) + "|" + strconv.FormatInt(amount, 10) + denom
}

func checkAddress(what string, addr address) {
	if !addr.IsValid() {
		panic("pqvault: invalid " + what + " address")
	}
	s := string(addr)
	for i := 0; i < len(s); i++ {
		if s[i] >= 'A' && s[i] <= 'Z' {
			panic("pqvault: " + what + " address must be lower case")
		}
	}
}

func balanceOf(id string) int64 {
	v, ok := balances.Get(id).(int64)
	if !ok {
		return 0
	}
	return v
}

// entry is one line of the history shown by Render.
type entry struct {
	height int64
	kind   string
	id     string  // identity whose balance changed
	other  address // depositor or recipient
	amount int64
	key    string // pqid key ID that authorised a withdrawal
	nonce  uint64
}

const maxHistory = 30

// The history is a ring of maxHistory cells linked in a cycle, made once, so
// each call overwrites one cell instead of rewriting a whole slice (as
// r/pqid's activity log; see docs/e2e-gnodev.md, "Gas growth").
type cell struct {
	e    entry
	used bool
	next *cell
}

var lastEntry *cell // the cell written last; lastEntry.next is the oldest

func logEntry(kind, id string, other address, amount int64, key string, nonce uint64) {
	lastEntry = lastEntry.next
	lastEntry.e = entry{height: runtime.ChainHeight(), kind: kind, id: id, other: other, amount: amount, key: key, nonce: nonce}
	lastEntry.used = true
}

// recentEntries returns the history, newest first.
func recentEntries() []entry {
	var out []entry
	for c, i := lastEntry.next, 0; i < maxHistory; c, i = c.next, i+1 {
		if c.used {
			out = append(out, c.e)
		}
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out
}

func quote(s string) string {
	if len(s) > 64 {
		s = s[:64] + "..."
	}
	return strconv.Quote(s)
}
