// Package qrcvault keeps GNOT for accounts behind a waiting period, with the
// one-time keys of the Quantum Recovery Commit registry as the circuit
// breaker. It is the second version of the example vault built on the
// registry, and like the first it is short enough to be read in full.
//
// In the first version, every withdrawal took a one-time key. Here the usual
// key of the account does the everyday part, slowly, and the one-time keys
// keep the last word:
//
//   - Request: the usual key of the account asks for a withdrawal of an
//     amount to an address. Nothing moves until the waiting period of the
//     account has passed. Then Release, which anyone may send, pays it.
//   - Stop: a one-time key of the account cancels the withdrawal that is
//     waiting, if any, and stops the usual key for good: it can no longer
//     request anything here, and only the one-time keys move the coins.
//   - Withdraw: a one-time key pays at once, as in the first version, and
//     cancels the withdrawal that is waiting, if any.
//
// Whoever holds only the usual key of an account can therefore do no more
// than ask, and the owner has the whole waiting period to stop the request
// with a one-time key, from any wallet: who sends a stop does not matter,
// the approval says what it does. The vault watches nothing and warns
// nobody. A request that is not stopped in time is paid, so the waiting
// period must be long enough for the owner to look, and the owner must
// look. The one-time keys, for their part, move the coins at once: they
// must be kept away from wherever the usual key is.
//
// An account chooses its waiting period when it deposits, between MinDelay
// and MaxDelay. A later deposit can lengthen it and nothing can shorten it,
// so a thief holding the usual key gains nothing by depositing. One ugnot is
// enough, though, to stretch the period to MaxDelay: the owner's own
// requests then wait as long, while a one-time key still pays at once.
//
// The wait counts from the time of the block a request lands in. On a chain
// that makes blocks only for transactions, that time can trail the real time
// after an idle spell, and the wait comes out shorter by as much. A chain
// that makes empty blocks, as tm2 validators do by default, keeps the gap to
// a few seconds.
//
// The registry gives an approval no deadline and no nonce, so the vault puts
// both in what a one-time key signs. A key approves by signing, through
// qrc.AuthorizeMessage with the package path of this realm, the line
// StopPayload or WithdrawPayload returns. The vault writes that line itself
// from the arguments it is given and reads none, so what runs is exactly
// what was signed.
//
//   - The nonce is the number of approvals the vault took from the account
//     so far, stops and withdrawals together. An approval must carry the
//     next one, so of two approvals made with the same nonce, only the first
//     to land goes through.
//   - The time limit is in Unix seconds, compared with the time of the block
//     the approval lands in. An approval that leaks or gets stuck cannot be
//     used after it.
//
// As in the first version, a refused approval leaves its one-time key
// unspent in the registry with its signature public, so a wallet never signs
// anything else with that key. The vault never spends the last unspent key
// of a commit, since a renewal needs one: the wallet must keep, for that
// renewal, a key that never signed anything.
//
// The vault pays out only where ugnot moves freely. On a chain that lets
// only some addresses send it, a deposit is refused rather than kept where
// nothing could pay it out.
//
// The realm has no owner, no administrator and no parameter that can change
// after deployment.
package qrcvault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"crypto/bech32"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-rootlatch001/qrc/v1"
	"gno.land/r/nym-rootlatch001/qrcregistry/v1"
)

// Denom is the only coin the vault takes: ugnot, a millionth of a GNOT.
const Denom = "ugnot"

// The shortest and the longest waiting period an account can choose, in
// seconds: a minute, enough to try the vault out, and thirty days.
const (
	MinDelay int64 = 60
	MaxDelay int64 = 30 * 24 * 60 * 60
)

// The package paths of the registry imported above and of the first version
// of the vault, for the links of the pages and for checkPayee.
const (
	registryPath = "gno.land/r/nym-rootlatch001/qrcregistry/v1"
	firstPath    = "gno.land/r/nym-rootlatch001/qrcvault/v1"
)

// holding is what the vault keeps for one account.
type holding struct {
	balance int64    // ugnot held for the account
	delay   int64    // seconds a requested withdrawal waits
	nonce   int      // approvals taken so far, hence the nonce of the next one
	pending *request // the withdrawal waiting to be released, or nil
	stopped bool     // set by Stop, for good: the usual key requests no more
}

// request is a withdrawal asked for with the usual key of an account. What
// the vault holds for the account always covers it: only Release and
// Withdraw take coins out, and Withdraw cancels it.
type request struct {
	amount    int64   // ugnot
	to        address // the address paid
	releaseAt int64   // Unix seconds, from which Release pays it
}

var (
	holdings avl.Tree // address -> *holding
	total    int64    // ugnot held for all accounts together
)

// Deposit adds the ugnot sent with the call to what the vault holds for the
// calling account, and makes its waiting period delay seconds, unless it is
// longer already. delay lies between MinDelay and MaxDelay. The account must
// already hold a commit in the registry, with a one-time key left unspent,
// or nothing could ever stop a withdrawal.
//
// The coins sent with a transaction go to the realm it calls, so this must
// be a direct call from the account, not one made through a script or
// another realm. Coins of any other kind are refused.
func Deposit(cur realm, delay int64) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("deposit with a direct call from the account, with the coins sent along")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("send ugnot with the call, and nothing else")
	}
	if delay < MinDelay || delay > MaxDelay {
		panic("the waiting period must be between " + strconv.FormatInt(MinDelay, 10) + " and " + strconv.FormatInt(MaxDelay, 10) + " seconds")
	}
	account := caller.Address()
	if !qrcregistry.Has(account) {
		panic("this account has no commit in the registry: protect it first, or nothing could stop a withdrawal")
	}
	// With one key left, the account can still renew, then stop or withdraw.
	// With none, it can do neither.
	if keysLeft(account) == 0 {
		panic("every one-time key of this account is spent, so nothing could stop a withdrawal")
	}

	amount := sent[0].Amount
	// The coins have arrived. Sending them on to the vault itself fails on a
	// chain where the vault may not send ugnot, and the deposit with it,
	// since nothing could pay them out there.
	coins := chain.Coins{chain.Coin{Denom: Denom, Amount: amount}}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), cur.Address(), coins)

	h := get(account)
	if h == nil {
		h = &holding{}
		holdings.Set(account.String(), h)
	}
	h.balance += amount
	total += amount
	if delay > h.delay {
		h.delay = delay
	}

	chain.Emit("Deposited",
		"account", account.String(),
		"amount", strconv.FormatInt(amount, 10),
		"balance", strconv.FormatInt(h.balance, 10),
		"delay", strconv.FormatInt(h.delay, 10),
	)
}

// Request asks for the payment of amount ugnot, out of what the vault holds
// for the calling account, to the address to. Release pays it once the
// waiting period of the account has passed; until then, Cancel or a
// one-time key can call it off. One request waits at a time.
//
// The caller must be the account itself, in a direct call or in a script it
// runs; a session key is refused. Nothing is requested for an account a
// one-time key stopped. to is written as the chain writes it, in lower-case
// bech32.
func Request(cur realm, amount int64, to address) {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("only the account itself can request a withdrawal")
	}
	if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
		panic("a withdrawal must be requested with the account's own key, not a session key")
	}
	account := caller.Address()
	h := get(account)
	if h == nil || h.balance == 0 {
		panic("the vault holds nothing for this account")
	}
	if h.stopped {
		panic("a one-time key stopped this account: only its one-time keys can take the coins out")
	}
	if h.pending != nil {
		panic("a withdrawal of this account is waiting already: cancel it, or let it be released, before asking again")
	}
	if amount <= 0 || amount > h.balance {
		panic("amount must be between 1 and " + strconv.FormatInt(h.balance, 10) + " ugnot, what the vault holds for this account")
	}
	checkPayee(to, cur.Address())

	r := &request{amount: amount, to: to, releaseAt: time.Now().Unix() + h.delay}
	h.pending = r

	chain.Emit("Requested",
		"account", account.String(),
		"to", to.String(),
		"amount", strconv.FormatInt(amount, 10),
		"releaseAt", strconv.FormatInt(r.releaseAt, 10),
	)
}

// Cancel calls off the withdrawal of the calling account that is waiting.
// The caller must be the account itself, as for Request.
func Cancel(cur realm) {
	caller := cur.Previous()
	if !caller.IsUser() {
		panic("only the account itself can cancel its withdrawal")
	}
	if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
		panic("a withdrawal must be cancelled with the account's own key, not a session key")
	}
	account := caller.Address()
	h := get(account)
	if h == nil || h.pending == nil {
		panic("no withdrawal of this account is waiting")
	}
	r := h.pending
	h.pending = nil

	chain.Emit("Cancelled",
		"account", account.String(),
		"to", r.to.String(),
		"amount", strconv.FormatInt(r.amount, 10),
	)
}

// Release pays the withdrawal of account that is waiting, once its time has
// come. Anyone may send it, since the request fixed the amount and the
// address. account is written as the chain writes it, in lower-case bech32.
func Release(cur realm, account address) {
	h := get(account)
	if h == nil || h.pending == nil {
		panic("no withdrawal of this account is waiting")
	}
	r := h.pending
	if now := time.Now().Unix(); now < r.releaseAt {
		panic("this withdrawal waits until " + strconv.FormatInt(r.releaseAt, 10) + ", and the block time is " + strconv.FormatInt(now, 10))
	}

	h.pending = nil
	h.balance -= r.amount
	total -= r.amount
	coins := chain.Coins{chain.Coin{Denom: Denom, Amount: r.amount}}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), r.to, coins)

	chain.Emit("Released",
		"account", account.String(),
		"to", r.to.String(),
		"amount", strconv.FormatInt(r.amount, 10),
		"balance", strconv.FormatInt(h.balance, 10),
	)
}

// Stop cancels the withdrawal of account that is waiting, if any, and stops
// the usual key of the account for good: from then on, only its one-time
// keys take the coins out, with Withdraw. It takes an approval signed with
// one-time key number leaf of the account: proofSHA256 and proofKeccak256
// are the proofs of qrc.AuthorizeMessage for the package path of this realm
// and the payload StopPayload(nonce, validUntil). The registry checks them
// and spends the key.
//
// nonce must be the next nonce of the account (see Nonce), and the block the
// stop lands in no later than validUntil, in Unix seconds. account is
// written as the chain writes it, in lower-case bech32.
//
// Anyone may send the transaction, since the approval fixes what it does: an
// owner who can no longer send from the account sends it from another
// wallet. In a transaction, the two proofs are written in base64, which the
// chain decodes before the call.
func Stop(cur realm, account address, nonce int, validUntil int64, leaf int, proofSHA256, proofKeccak256 []byte) {
	h := get(account)
	if h == nil {
		panic("this account never deposited here")
	}
	if h.stopped {
		panic("this account is stopped already: its one-time keys can withdraw")
	}
	checkApproval(account, h, nonce, validUntil)

	payload := StopPayload(nonce, validUntil)
	qrcregistry.Authorize(cross(cur), account, leaf, []byte(payload), proofSHA256, proofKeccak256)

	cancelled := h.pending
	h.pending = nil
	h.stopped = true
	h.nonce++

	chain.Emit("Stopped",
		"account", account.String(),
		"nonce", strconv.Itoa(nonce),
		"leaf", strconv.Itoa(leaf),
		"cancelled", amountOf(cancelled),
	)
}

// Withdraw pays amount ugnot, out of what the vault holds for account, to
// the address to, at once, and cancels the withdrawal of account that is
// waiting, if any. It takes an approval signed with one-time key number leaf
// of the account for the payload WithdrawPayload(amount, to, nonce,
// validUntil), and otherwise follows the rules of Stop. It works whether or
// not the account was stopped. to is written as the chain writes it, in
// lower-case bech32.
func Withdraw(cur realm, account address, amount int64, to address, nonce int, validUntil int64, leaf int, proofSHA256, proofKeccak256 []byte) {
	h := get(account)
	if h == nil || h.balance == 0 {
		panic("the vault holds nothing for this account")
	}
	if amount <= 0 || amount > h.balance {
		panic("amount must be between 1 and " + strconv.FormatInt(h.balance, 10) + " ugnot, what the vault holds for this account")
	}
	checkPayee(to, cur.Address())
	checkApproval(account, h, nonce, validUntil)

	payload := WithdrawPayload(amount, to, nonce, validUntil)
	qrcregistry.Authorize(cross(cur), account, leaf, []byte(payload), proofSHA256, proofKeccak256)

	cancelled := h.pending
	h.pending = nil
	h.balance -= amount
	h.nonce++
	total -= amount
	coins := chain.Coins{chain.Coin{Denom: Denom, Amount: amount}}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), to, coins)

	chain.Emit("Withdrawn",
		"account", account.String(),
		"to", to.String(),
		"amount", strconv.FormatInt(amount, 10),
		"nonce", strconv.Itoa(nonce),
		"leaf", strconv.Itoa(leaf),
		"balance", strconv.FormatInt(h.balance, 10),
		"cancelled", amountOf(cancelled),
	)
}

// StopPayload returns the line a one-time key of an account signs to approve
// a stop, with the given nonce and time limit, in Unix seconds. For
// instance:
//
//	stop nonce 0 valid until 1767225600
func StopPayload(nonce int, validUntil int64) string {
	return "stop nonce " + strconv.Itoa(nonce) + " valid until " + strconv.FormatInt(validUntil, 10)
}

// WithdrawPayload returns the line a one-time key of an account signs to
// approve the payment of amount ugnot to the address to, with the given
// nonce and time limit, in Unix seconds. For instance:
//
//	withdraw 2500000ugnot to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 1 valid until 1767225600
func WithdrawPayload(amount int64, to address, nonce int, validUntil int64) string {
	return "withdraw " + strconv.FormatInt(amount, 10) + Denom +
		" to " + to.String() +
		" nonce " + strconv.Itoa(nonce) +
		" valid until " + strconv.FormatInt(validUntil, 10)
}

// Balance returns the ugnot the vault holds for account, written as the
// chain writes it.
func Balance(account address) int64 {
	if h := get(account); h != nil {
		return h.balance
	}
	return 0
}

// Delay returns the waiting period of account, written as the chain writes
// it, in seconds: 0 if it never deposited.
func Delay(account address) int64 {
	if h := get(account); h != nil {
		return h.delay
	}
	return 0
}

// Nonce returns the nonce the next approval of account, written as the
// chain writes it, must carry: the number of approvals the vault took from
// it so far.
func Nonce(account address) int {
	if h := get(account); h != nil {
		return h.nonce
	}
	return 0
}

// Stopped reports whether a one-time key stopped account, written as the
// chain writes it.
func Stopped(account address) bool {
	if h := get(account); h != nil {
		return h.stopped
	}
	return false
}

// Pending returns the withdrawal of account, written as the chain writes it,
// that is waiting: its amount in ugnot, the address it pays and the time, in
// Unix seconds, from which Release pays it. ok is false if none is waiting.
func Pending(account address) (amount int64, to address, releaseAt int64, ok bool) {
	h := get(account)
	if h == nil || h.pending == nil {
		return 0, "", 0, false
	}
	return h.pending.amount, h.pending.to, h.pending.releaseAt, true
}

// Total returns the ugnot the vault holds for all accounts together, and the
// number of accounts that ever deposited.
func Total() (amount int64, accounts int) {
	return total, holdings.Size()
}

// Lookup returns what the vault keeps for account, written as the chain
// writes it, as a flat JSON object, or null if it never deposited:
//
//	{"account":"g1...","balance":2500000,"delay":86400,"nonce":0,"stopped":false}
//
// balance is in ugnot, delay in seconds and nonce is that of the next
// approval. While a withdrawal waits, the object also holds pendingAmount,
// in ugnot, pendingTo, and releaseAt, in Unix seconds.
func Lookup(account address) string {
	h := get(account)
	if h == nil {
		return "null"
	}
	var b strings.Builder
	b.WriteString(`{"account":"` + account.String() + `"`)
	b.WriteString(`,"balance":` + strconv.FormatInt(h.balance, 10))
	b.WriteString(`,"delay":` + strconv.FormatInt(h.delay, 10))
	b.WriteString(`,"nonce":` + strconv.Itoa(h.nonce))
	b.WriteString(`,"stopped":` + strconv.FormatBool(h.stopped))
	if r := h.pending; r != nil {
		b.WriteString(`,"pendingAmount":` + strconv.FormatInt(r.amount, 10))
		b.WriteString(`,"pendingTo":"` + r.to.String() + `"`)
		b.WriteString(`,"releaseAt":` + strconv.FormatInt(r.releaseAt, 10))
	}
	b.WriteString("}")
	return b.String()
}

func get(account address) *holding {
	v := holdings.Get(account.String())
	if v == nil {
		return nil
	}
	return v.(*holding)
}

// checkPayee panics unless the vault, at address vault, can pay to: an
// address written as the chain writes it, other than the vault's own and
// those of the registry and of the first version of the vault.
func checkPayee(to, vault address) {
	// The same 20 bytes also read in upper case and under the bech32m
	// checksum, which IsValid accepts. One spelling keeps the line a key
	// signs, the event and the checks below in step.
	if spelled, ok := canonical(to.String()); !ok || spelled != to {
		panic("to must be an address written as the chain writes it, in lower-case bech32")
	}
	// Coins paid to the vault would stay in it, held for no account, and so
	// would coins paid to the registry or to the first version of the vault.
	if to == vault {
		panic("the vault cannot pay itself")
	}
	if to == chain.PackageAddress(registryPath) || to == chain.PackageAddress(firstPath) {
		panic("the vault cannot pay the registry or the first vault: coins paid there would be held for no account")
	}
}

// checkApproval panics unless the vault can take an approval of account with
// nonce and validUntil now. It looks at nothing a key signed, so a wallet
// learns of a refusal before signing anything.
func checkApproval(account address, h *holding, nonce int, validUntil int64) {
	if nonce != h.nonce {
		panic("this approval carries nonce " + strconv.Itoa(nonce) + ", and the next approval of this account must carry nonce " + strconv.Itoa(h.nonce))
	}
	if now := time.Now().Unix(); now > validUntil {
		panic("this approval was valid until " + strconv.FormatInt(validUntil, 10) + ", and the block time is " + strconv.FormatInt(now, 10))
	}
	if keysLeft(account) < 2 {
		panic("one unspent one-time key is left, kept for a renewal: renew the keys of this account, then try again")
	}
}

// amountOf returns the amount of r in ugnot, or "0" if r is nil, for events.
func amountOf(r *request) string {
	if r == nil {
		return "0"
	}
	return strconv.FormatInt(r.amount, 10)
}

// keysLeft returns the number of one-time keys of the current commit of
// account that were never spent, as the registry reports it. The account
// must hold a commit.
func keysLeft(account address) int {
	record := qrcregistry.Lookup(account)
	return qrc.Leaves(intField(record, "height")) - intField(record, "usedCount")
}

// intField returns the integer field name of the flat JSON object record,
// which Lookup writes. No value of that object can hold a quote, so the
// name between quotes is found only where the field is.
func intField(record, name string) int {
	key := `"` + name + `":`
	at := strings.Index(record, key)
	if at < 0 {
		panic("the registry reported no " + name)
	}
	digits := record[at+len(key):]
	end := 0
	for end < len(digits) && digits[end] >= '0' && digits[end] <= '9' {
		end++
	}
	n, err := strconv.Atoi(digits[:end])
	if err != nil {
		panic("the registry reported no " + name)
	}
	return n
}

// Render shows the vault: its home page for an empty path, the page of an
// account for "<address>" or "account?address=<address>".
func Render(path string) string {
	route, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		route, query = path[:i], path[i+1:]
	}
	switch route {
	case "":
		return renderHome()
	case "account":
		// A space typed around the address arrives as '+'.
		return renderAccount(strings.Trim(queryValue(query, "address"), "+"))
	}
	return renderAccount(route)
}

func renderHome() string {
	amount, accounts := Total()

	var b strings.Builder
	b.WriteString("# Vault\n\n")
	b.WriteString("GNOT kept here leaves slowly when the usual key of an account asks, and at once when one of its one-time keys does. ")
	b.WriteString("An account deposits with an ordinary transaction, once it holds a Quantum Recovery Commit in the ")
	b.WriteString("[registry](" + realmLink(registryPath, "") + "), and chooses a waiting period. ")
	b.WriteString("A withdrawal its usual key requests is paid only when that period is over, ")
	b.WriteString("and until then one of its one-time keys can stop it, from any wallet. ")
	b.WriteString("Whoever steals the usual key of an account can only ask, and the owner has the waiting period to say no.\n\n")
	b.WriteString("The vault holds **" + gnot(amount) + " GNOT** for **" + strconv.Itoa(accounts) + "** ")
	b.WriteString(plural(accounts, "account", "accounts") + ".\n\n")

	b.WriteString("## Look up an account\n\n")
	b.WriteString("<gno-form path=\"account\">\n")
	b.WriteString("\t<gno-input name=\"address\" type=\"text\" placeholder=\"Address (g1...)\" />\n")
	b.WriteString("</gno-form>\n\n")

	b.WriteString("## What moves the coins\n\n")
	b.WriteString("| | Approved by | Takes effect |\n|---|---|---|\n")
	b.WriteString("| Request | the usual key of the account | after the waiting period, when anyone sends Release |\n")
	b.WriteString("| Cancel | the usual key of the account | at once |\n")
	b.WriteString("| Stop | a one-time key | at once: the waiting withdrawal is cancelled, and the usual key can request no more |\n")
	b.WriteString("| Withdraw | a one-time key | at once |\n\n")

	b.WriteString("A one-time key approves a stop or a withdrawal by signing, for this realm, a line such as\n\n")
	b.WriteString("    " + StopPayload(0, 1767225600) + "\n")
	b.WriteString("    " + WithdrawPayload(2500000, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 1, 1767225600) + "\n\n")
	b.WriteString("The nonce counts the approvals the vault took from the account, ")
	b.WriteString("and the last number is a time, in Unix seconds, after which the approval is refused. ")
	b.WriteString("Anyone can then send it: the line says what it does.\n\n")
	b.WriteString("The vault watches nothing and warns nobody: a withdrawal nobody stops in time is paid. ")
	b.WriteString("This realm is an example built on the registry. It has no owner and nobody can change it. ")
	b.WriteString("[The first version](" + realmLink(firstPath, "") + "), where every withdrawal takes a one-time key, stays as it was.\n")
	return b.String()
}

func renderAccount(input string) string {
	// The chain writes addresses in lower case, QR codes in upper case.
	account, ok := canonical(strings.ToLower(input))
	if !ok {
		return "# Not an address\n\nAn account page needs a valid address, such as `g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5`.\n"
	}

	var b strings.Builder
	b.WriteString("# " + account.String() + "\n\n")
	h := get(account)
	if h == nil {
		if !qrcregistry.Has(account) {
			b.WriteString("This account has no commit in the [registry](" + realmLink(registryPath, "") + "), ")
			b.WriteString("so it cannot deposit here.\n")
			return b.String()
		}
		b.WriteString("This account never deposited here.\n")
		b.WriteString("\n[Its commit in the registry](" + realmLink(registryPath, account.String()) + ")\n")
		return b.String()
	}

	b.WriteString("The vault holds **" + gnot(h.balance) + " GNOT** for this account.\n\n")
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Waiting period | " + duration(h.delay) + " |\n")
	if h.stopped {
		b.WriteString("| Usual key | stopped: only the one-time keys take the coins out |\n")
	} else {
		b.WriteString("| Usual key | can request withdrawals |\n")
	}
	b.WriteString("| Nonce of the next approval | " + strconv.Itoa(h.nonce) + " |\n")
	b.WriteString("| One-time keys left | " + strconv.Itoa(keysLeft(account)) + " |\n")
	if r := h.pending; r != nil {
		b.WriteString("\n## Waiting withdrawal\n\n")
		b.WriteString("**" + gnot(r.amount) + " GNOT** to `" + r.to.String() + "`. ")
		b.WriteString("Anyone can send Release from " + when(r.releaseAt) + ". ")
		b.WriteString("Until it lands, a one-time key of the account can stop it.\n")
	}
	b.WriteString("\n[Its commit in the registry](" + realmLink(registryPath, account.String()) + ")\n")
	return b.String()
}

// canonical returns the address written in input, spelled as the chain
// writes it and as the vault keeps holdings: in lower case, with the bech32
// checksum. IsValid also accepts the bech32m checksum, under which the same
// address reads differently.
func canonical(input string) (address, bool) {
	hrp, data, err := bech32.DecodeToBase256(input)
	if err != nil || hrp != "g" || len(data) != 20 {
		return "", false
	}
	spelled, err := bech32.EncodeFromBase256(hrp, data)
	if err != nil {
		return "", false
	}
	return address(spelled), true
}

// realmLink returns the link to a page of the realm at pkgPath on gnoweb.
func realmLink(pkgPath, page string) string {
	link := "/" + strings.TrimPrefix(pkgPath, "gno.land/")
	if page != "" {
		link += ":" + page
	}
	return link
}

// gnot writes an amount of ugnot in GNOT.
func gnot(amount int64) string {
	whole := strconv.FormatInt(amount/1000000, 10)
	fraction := amount % 1000000
	if fraction == 0 {
		return whole
	}
	// Six digits, the leading zeros kept, then the trailing ones dropped.
	digits := strconv.FormatInt(fraction+1000000, 10)[1:]
	return whole + "." + strings.TrimRight(digits, "0")
}

// duration writes a number of seconds in days, hours, minutes and seconds,
// leaving out the units that are zero: "2 minutes", "1 day 12 hours".
func duration(seconds int64) string {
	sizes := []int64{24 * 60 * 60, 60 * 60, 60, 1}
	ones := []string{"day", "hour", "minute", "second"}
	manys := []string{"days", "hours", "minutes", "seconds"}
	var parts []string
	for i, size := range sizes {
		if n := seconds / size; n > 0 {
			parts = append(parts, strconv.FormatInt(n, 10)+" "+plural(int(n), ones[i], manys[i]))
			seconds -= n * size
		}
	}
	if len(parts) == 0 {
		return "0 seconds"
	}
	return strings.Join(parts, " ")
}

// when writes a time in Unix seconds as a date and a time of day in UTC.
func when(unix int64) string {
	return time.Unix(unix, 0).UTC().Format("2006-01-02 15:04:05") + " UTC"
}

func plural(n int, one, many string) string {
	if n == 1 {
		return one
	}
	return many
}

// queryValue returns the raw value of the first parameter called name in a
// URL query string, or "". Values are not unescaped: the only one read here
// is an address, which needs no escaping.
func queryValue(query, name string) string {
	for _, part := range strings.Split(query, "&") {
		if strings.HasPrefix(part, name+"=") {
			return part[len(name)+1:]
		}
	}
	return ""
}
