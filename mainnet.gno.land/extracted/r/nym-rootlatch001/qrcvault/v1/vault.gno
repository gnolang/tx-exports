// Package qrcvault is a vault for GNOT that only the one-time keys of an
// account can open. It is an example of a realm built on the Quantum
// Recovery Commit registry, short enough to be read in full.
//
// An account deposits GNOT for itself with an ordinary transaction, once it
// holds a commit in the registry. Nothing its usual key signs takes the
// coins out again: every withdrawal is approved with one of its one-time
// keys, which this realm hands to the registry's Authorize. Whoever broke
// the usual key can send transactions for the account but cannot sign with
// those keys, so the coins stay where they are. The owner, for their part,
// can withdraw from any wallet: who sends the transaction does not matter,
// the coins go where the approval says.
//
// The registry gives an approval no deadline and no nonce, so an app puts
// both in what the key signs. A key approves a withdrawal by signing,
// through qrc.AuthorizeMessage with the package path of this realm, the
// line WithdrawPayload returns: the amount, the address paid, a nonce and a
// time limit. The vault writes that line itself from the arguments of
// Withdraw and reads none it is given, so what runs is exactly what was
// signed.
//
//   - The nonce is the number of withdrawals the account made so far. A
//     withdrawal must carry the next one, so of two approvals made with the
//     same nonce, only the first to land goes through. Signing a second one
//     cancels nothing by itself: the first stays good until the second
//     lands or its own time limit passes.
//   - The time limit is in Unix seconds, compared with the time of the block
//     the withdrawal lands in. An approval that leaks or gets stuck cannot
//     be used after it.
//
// A refused withdrawal leaves its one-time key unspent in the registry, but
// its signature is public by then: a wallet never signs anything else with
// that key. The vault never spends the last unspent key of a commit, since a
// renewal needs one, and without a renewal nothing could take the coins out
// any more. It counts the keys the registry reports unspent and cannot know
// which of them signed a refused or a dropped transaction, so the wallet
// must itself keep, for the renewal, a key that never signed anything. The
// journal of the RootLatch library does.
//
// The vault pays out only where ugnot moves freely. On a chain that lets
// only some addresses send it, a deposit is refused rather than kept where
// no withdrawal could reach it.
//
// The realm has no owner, no administrator and no parameter that can change
// after deployment.
package qrcvault

import (
	"chain"
	"chain/banker"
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

// registryPath is the package path of the registry imported above, for the
// links of the pages.
const registryPath = "gno.land/r/nym-rootlatch001/qrcregistry/v1"

// holding is what the vault keeps for one account.
type holding struct {
	balance int64 // ugnot held for the account
	nonce   int   // withdrawals made so far, hence the nonce of the next one
}

var (
	holdings avl.Tree // address -> *holding
	total    int64    // ugnot held for all accounts together
)

// Deposit adds the ugnot sent with the call to what the vault holds for the
// calling account. The account must already hold a commit in the registry,
// with a one-time key left unspent, or nothing could ever take the coins
// out.
//
// The coins sent with a transaction go to the realm it calls, so this must
// be a direct call from the account, not one made through a script or
// another realm. Coins of any other kind are refused.
func Deposit(cur realm) {
	caller := cur.Previous()
	if !caller.IsUserCall() {
		panic("deposit with a direct call from the account, with the coins sent along")
	}
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != Denom || sent[0].Amount <= 0 {
		panic("send ugnot with the call, and nothing else")
	}
	account := caller.Address()
	if !qrcregistry.Has(account) {
		panic("this account has no commit in the registry: protect it first, or nothing could take the coins out")
	}
	// With one key left, the account can still renew, then withdraw. With
	// none, it can do neither.
	if keysLeft(account) == 0 {
		panic("every one-time key of this account is spent, so nothing could take the coins out")
	}

	amount := sent[0].Amount
	// The coins have arrived. Sending them on to the vault itself fails on a
	// chain where the vault may not send ugnot, and the deposit with it,
	// since no withdrawal could pay them out there.
	coins := chain.Coins{chain.Coin{Denom: Denom, Amount: amount}}
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(cur.Address(), cur.Address(), coins)

	h := get(account)
	if h == nil {
		h = &holding{}
		holdings.Set(account.String(), h)
	}
	h.balance += amount
	total += amount

	chain.Emit("Deposited",
		"account", account.String(),
		"amount", strconv.FormatInt(amount, 10),
		"balance", strconv.FormatInt(h.balance, 10),
	)
}

// Withdraw pays amount ugnot, out of what the vault holds for account, to
// the address to. It takes an approval signed with one-time key number leaf
// of the account: proofSHA256 and proofKeccak256 are the proofs of
// qrc.AuthorizeMessage for the package path of this realm and the payload
// WithdrawPayload(amount, to, nonce, validUntil). The registry checks them
// and spends the key.
//
// nonce must be the next nonce of the account (see Nonce), and the block
// the withdrawal lands in no later than validUntil, in Unix seconds.
// account is written as the chain writes it, in lower-case bech32.
//
// Anyone may send the transaction, since the approval fixes what it does.
// In a transaction, the two proofs are written in base64, which the chain
// decodes before the call.
func Withdraw(cur realm, account address, amount int64, to address, nonce int, validUntil int64, leaf int, proofSHA256, proofKeccak256 []byte) {
	h := get(account)
	if h == nil || h.balance == 0 {
		panic("the vault holds nothing for this account")
	}
	if amount <= 0 || amount > h.balance {
		panic("amount must be between 1 and " + strconv.FormatInt(h.balance, 10) + " ugnot, what the vault holds for this account")
	}
	if !to.IsValid() {
		panic("to is not an address")
	}
	// Coins paid to the vault would stay in it, held for no account.
	if strings.ToLower(to.String()) == cur.Address().String() {
		panic("the vault cannot pay itself")
	}
	if nonce != h.nonce {
		panic("this approval carries nonce " + strconv.Itoa(nonce) + ", and the next withdrawal of this account must carry nonce " + strconv.Itoa(h.nonce))
	}
	if now := time.Now().Unix(); now > validUntil {
		panic("this approval was valid until " + strconv.FormatInt(validUntil, 10) + ", and the block time is " + strconv.FormatInt(now, 10))
	}
	if keysLeft(account) < 2 {
		panic("one unspent one-time key is left, kept for a renewal: renew the keys of this account, then withdraw")
	}

	payload := WithdrawPayload(amount, to, nonce, validUntil)
	qrcregistry.Authorize(cross(cur), account, leaf, []byte(payload), proofSHA256, proofKeccak256)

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
	)
}

// WithdrawPayload returns the line a one-time key of an account signs to
// approve the payment of amount ugnot to the address to, with the given
// nonce and time limit, in Unix seconds. For instance:
//
//	withdraw 2500000ugnot to g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5 nonce 0 valid until 1767225600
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

// Nonce returns the nonce the next withdrawal of account, written as the
// chain writes it, must carry: the number of withdrawals it made so far.
func Nonce(account address) int {
	if h := get(account); h != nil {
		return h.nonce
	}
	return 0
}

// Total returns the ugnot the vault holds for all accounts together, and the
// number of accounts that ever deposited.
func Total() (amount int64, accounts int) {
	return total, holdings.Size()
}

func get(account address) *holding {
	v := holdings.Get(account.String())
	if v == nil {
		return nil
	}
	return v.(*holding)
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
	b.WriteString("A vault for GNOT that only the one-time keys of an account can open. ")
	b.WriteString("An account deposits with an ordinary transaction, once it holds a Quantum Recovery Commit in the ")
	b.WriteString("[registry](" + registryLink("") + "). ")
	b.WriteString("Every withdrawal is approved with one of its one-time keys, ")
	b.WriteString("so whoever breaks the usual key of the account still cannot take the coins out.\n\n")
	b.WriteString("The vault holds **" + gnot(amount) + " GNOT** for **" + strconv.Itoa(accounts) + "** ")
	b.WriteString(plural(accounts, "account", "accounts") + ".\n\n")

	b.WriteString("## Look up an account\n\n")
	b.WriteString("<gno-form path=\"account\">\n")
	b.WriteString("\t<gno-input name=\"address\" type=\"text\" placeholder=\"Address (g1...)\" />\n")
	b.WriteString("</gno-form>\n\n")

	b.WriteString("## How a withdrawal is approved\n\n")
	b.WriteString("A one-time key of the account signs, for this realm, a line such as\n\n")
	b.WriteString("    " + WithdrawPayload(2500000, "g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5", 0, 1767225600) + "\n\n")
	b.WriteString("The nonce is the number of withdrawals the account made so far, ")
	b.WriteString("and the last number a time, in Unix seconds, after which the approval is refused. ")
	b.WriteString("Anyone can then send the withdrawal: the coins go where the line says.\n\n")
	b.WriteString("This realm is an example built on the registry. It has no owner and nobody can change it.\n")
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
	b.WriteString("The vault holds **" + gnot(Balance(account)) + " GNOT** for this account.\n\n")
	if !qrcregistry.Has(account) {
		b.WriteString("This account has no commit in the [registry](" + registryLink("") + "), ")
		b.WriteString("so it cannot deposit here.\n")
		return b.String()
	}
	b.WriteString("| | |\n|---|---|\n")
	b.WriteString("| Nonce of the next withdrawal | " + strconv.Itoa(Nonce(account)) + " |\n")
	b.WriteString("| One-time keys left | " + strconv.Itoa(keysLeft(account)) + " |\n")
	b.WriteString("\n[Its commit in the registry](" + registryLink(account.String()) + ")\n")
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

// registryLink returns the link to a page of the registry on gnoweb.
func registryLink(page string) string {
	link := "/" + strings.TrimPrefix(registryPath, "gno.land/")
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
