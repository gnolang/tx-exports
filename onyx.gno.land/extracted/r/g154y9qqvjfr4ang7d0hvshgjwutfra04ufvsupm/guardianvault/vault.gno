package guardianvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

// Short window for Onyx demonstrations, not suitable for real savings.
const delay int64 = 30
const lifetime int64 = 1800

var vaults = make(map[address]*vault)

type vault struct {
	owner           address
	balance         int64
	guardians       []address
	threshold       int
	round           int64
	votes           map[address]address
	target          address
	unlock, expires int64
}

func require(ok bool, why string) {
	if !ok {
		panic(why)
	}
}
func caller(cur realm, payable bool) address {
	require(cur.Previous().IsUserCall(), "Direct calls only")
	_, _, _, session := runtime.GetSessionInfo()
	require(!session, "Use the main account key")
	if !payable {
		require(len(unsafe.OriginSend()) == 0, "Send funds only with Deposit")
	}
	return cur.Previous().Address()
}
func get(id address) *vault           { v := vaults[id]; require(v != nil, "Unknown vault"); return v }
func (v *vault) checkOwner(a address) { require(v.owner == a, "Owner only") }
func (v *vault) reset() {
	v.round++
	v.votes = make(map[address]address)
	v.target = ""
	v.unlock = 0
	v.expires = 0
}
func (v *vault) guardian(a address) bool {
	for _, g := range v.guardians {
		if g == a {
			return true
		}
	}
	return false
}
func (v *vault) configure(csv string, k int) {
	require(len(csv) <= 409, "Too many guardians")
	names := strings.Split(csv, ",")
	require(len(names) <= 10 && k >= 2 && k <= len(names), "Invalid threshold")
	list := make([]address, 0, len(names))
	seen := make(map[address]bool)
	for _, s := range names {
		a := address(strings.TrimSpace(s))
		require(a.IsValid() && a != v.owner, "Invalid guardian")
		require(!seen[a], "Duplicate guardian")
		seen[a] = true
		list = append(list, a)
	}
	v.guardians = list
	v.threshold = k
	v.reset()
}

// The creator address remains the lookup key after a recovery.
func Create(cur realm, guardians string, threshold int) {
	a := caller(cur, false)
	require(vaults[a] == nil, "Vault exists")
	v := &vault{owner: a}
	v.configure(guardians, threshold)
	vaults[a] = v
}

// Replace the entire policy atomically. No approvals survive a policy change.
func Configure(cur realm, id address, guardians string, threshold int) {
	v := get(id)
	v.checkOwner(caller(cur, false))
	v.configure(guardians, threshold)
}
func Deposit(cur realm, id address) {
	v := get(id)
	v.checkOwner(caller(cur, true))
	coins := unsafe.OriginSend()
	require(len(coins) == 1 && coins[0].Denom == "ugnot" && coins[0].Amount > 0, "Send ugnot only")
	require(v.balance+coins[0].Amount > v.balance, "Amount overflow")
	v.balance += coins[0].Amount
}
func (v *vault) debit(a address, amount int64) {
	v.checkOwner(a)
	require(amount > 0 && amount <= v.balance, "Invalid amount")
	v.balance -= amount
}
func Withdraw(cur realm, id address, amount int64) {
	v := get(id)
	v.debit(caller(cur, false), amount)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), v.owner, chain.Coins{{Denom: "ugnot", Amount: amount}})
}

// A first vote proposes. Guardians can change votes before quorum, so one
// dissenter cannot occupy the only proposal slot and block an honest quorum.
func (v *vault) vote(a, n address, round, h int64) {
	require(v.guardian(a), "Guardians only")
	require(round == v.round, "Stale round")
	require(n.IsValid() && n != v.owner && !v.guardian(n), "Use a fresh address")
	require(v.unlock == 0, "Quorum locked")
	require(v.expires == 0 || h < v.expires, "Round expired")
	require(v.votes[a] != n, "Already approved")
	v.votes[a] = n
	if v.expires == 0 {
		v.expires = h + lifetime
	}
	count := 0
	for _, g := range v.guardians {
		if v.votes[g] == n {
			count++
		}
	}
	if count >= v.threshold {
		v.target = n
		v.unlock = h + delay
		v.expires = v.unlock + lifetime
	}
}
func Approve(cur realm, id address, nominee address, round int64) {
	get(id).vote(caller(cur, false), nominee, round, runtime.ChainHeight())
}
func Cancel(cur realm, id address, round int64) {
	v := get(id)
	v.checkOwner(caller(cur, false))
	require(v.round == round && v.expires != 0, "No matching recovery")
	v.reset()
}
func Expire(cur realm, id address, round int64) {
	caller(cur, false)
	v := get(id)
	require(round == v.round && v.expires != 0 && runtime.ChainHeight() >= v.expires, "Not expired")
	v.reset()
}
func (v *vault) finish(a address, round, h int64) {
	require(round == v.round, "Stale round")
	require(v.unlock != 0 && h >= v.unlock && h < v.expires, "Not ready")
	require(a == v.target, "New owner must sign")
	v.owner = a
	v.reset()
}
func Finalize(cur realm, id address, round int64) {
	get(id).finish(caller(cur, false), round, runtime.ChainHeight())
}

func num(n int64) string { return strconv.FormatInt(n, 10) }

// Compact read API. Fields contain validated addresses or decimal integers only.
func Snapshot(id address) string {
	v := vaults[id]
	if v == nil {
		return "missing"
	}
	s := string(v.owner) + "|" + num(v.balance) + "|" + strconv.Itoa(v.threshold) + "|" + num(v.round) + "|" + num(runtime.ChainHeight()) + "|" + string(v.target) + "|" + num(v.unlock) + "|" + num(v.expires)
	for _, g := range v.guardians {
		s += "|" + string(g) + ":" + string(v.votes[g])
	}
	return s
}
func Render(path string) string {
	s := "# Guardian Vault\n\n"
	id := address(strings.TrimPrefix(path, "/"))
	v := vaults[id]
	if v == nil {
		return s + "Use Create with guardian addresses separated by commas and a threshold. Open `:<creator address>` to view a vault. Only deposited ugnot is recoverable. Onyx testnet only."
	}
	h := runtime.ChainHeight()
	s += "Owner: `" + string(v.owner) + "`\n\nBalance: **" + num(v.balance) + " ugnot**\n\n## Guardians (" + strconv.Itoa(v.threshold) + " required)\n\n"
	for _, g := range v.guardians {
		s += "* `" + string(g) + "`"
		if v.votes[g] != "" {
			s += " voted for `" + string(v.votes[g]) + "`"
		}
		s += "\n"
	}
	s += "\n## Recovery round " + num(v.round) + "\n\nBlock " + num(h) + ". "
	if v.expires == 0 {
		return s + "No recovery pending."
	}
	if h >= v.expires {
		return s + "Expired. Call Expire to clear votes."
	}
	if v.unlock == 0 {
		return s + "Waiting for approvals until block " + num(v.expires) + "."
	}
	s += "Proposed owner: `" + string(v.target) + "`. Owner can cancel until finalized. "
	if h < v.unlock {
		return s + num(v.unlock-h) + " blocks remaining. Refresh to update."
	}
	return s + "New owner can finalize before block " + num(v.expires) + "."
}
