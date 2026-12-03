// Package payables is a stablecoin payables registry for humans and AI
// agents on Gno.land, ported from the Aevum PayablesAgent (Solidity).
//
// An invoice is a request for payment in ugnot (the native GNOT token,
// 1 GNOT = 1,000,000 ugnot). Anyone may create an invoice asking a payer
// to pay a payee. The payer pays it directly, or authorizes an AI agent
// with a spend cap and an expiry; the agent may then pay that payer's
// invoices, but only up to the cap, only before expiry, and only until the
// owner revokes the authorization. That is the least-privilege control
// surface: a compromised or buggy agent can never drain the owner, it can
// only spend what was explicitly allowed, for as long as it was allowed.
//
// PAYMENT MODEL — HOW THIS GNO PORT DIFFERS FROM THE SOLIDITY ORIGINAL.
//
// The Solidity contract never custodies funds: paying pulls the stablecoin
// straight from the payer to the payee with ERC-20 transferFrom, so the
// payer must approve the contract first. Gno has no ERC-20 and no
// transferFrom: a realm cannot pull coins out of a user's wallet. So this
// realm uses an escrow/deposit model instead:
//
//   - A payer first deposits ugnot into the realm with Deposit (the coins
//     arrive with the transaction's send envelope and are credited to the
//     payer's tracked balance).
//   - PayInvoice and PayInvoiceAsAgent draw from the payer's deposited
//     balance and forward the coins to the payee with the chain banker.
//   - A payer may withdraw any unspent deposit at any time with Withdraw.
//   - An agent spends only the owner's deposited funds, within its cap and
//     expiry, and the owner can revoke the authorization at any time.
//
// The realm therefore custodies the deposited ugnot, unlike the Solidity
// version. The invoice lifecycle and the allowance semantics (cap, spent,
// expiry, active, revoke, re-authorize resets spent) are identical to the
// Solidity original.
//
// Original work written for the Gnome Tavern Hackathon (DoraHacks).
// No code was copied from any existing Gno payment contract.
package payables

import (
	"chain"
	"chain/banker"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"
)

// ------------------------------------------------------------------
// Constants
// ------------------------------------------------------------------

// Denom is the native coin this realm settles in.
const Denom = "ugnot"

// UgnotPerGNOT is how many ugnot make one GNOT.
const UgnotPerGNOT int64 = 1000000

// pkgPath is this realm's on-chain path, used to read its own balance.
const pkgPath = "gno.land/r/g1qg09d222yep2gfh3qnrwueh2x5jyl6qzxfvt75/payables"

// Invoice lifecycle states.
const (
	StatusCreated   = 0
	StatusPaid      = 1
	StatusCancelled = 2
)

// ------------------------------------------------------------------
// Types
// ------------------------------------------------------------------

// Invoice is a request for payment.
// Payer is the address expected to pay (human or agent owner).
// Payee is the address that receives the ugnot on payment.
// Amount is in ugnot. Memo is a human-readable note.
// DueDate is a unix timestamp the invoice is due. Informational: paying
// late is still allowed, the date is not enforced on payment.
// Status is StatusCreated, StatusPaid or StatusCancelled.
// CreatedAt is the unix timestamp the invoice was created (block time).
type Invoice struct {
	Payer     address
	Payee     address
	Amount    int64
	Memo      string
	DueDate   int64
	Status    int
	CreatedAt int64
}

// AgentAllowance is a scoped spending authorization for one agent.
// Cap is the maximum total the agent may ever spend for the owner.
// Spent is the total the agent has already spent.
// Expiry is the unix timestamp after which the authorization is dead.
// Active is false once revoked (or never authorized).
type AgentAllowance struct {
	Cap    int64
	Spent  int64
	Expiry int64
	Active bool
}

// ------------------------------------------------------------------
// State
// ------------------------------------------------------------------

// All invoices, in creation order. An invoice's id is its index.
var invoices []Invoice

// owner => agent => allowance.
var allowances = map[address]map[address]AgentAllowance{}

// payer => deposited ugnot balance held by this realm.
var deposits = map[address]int64{}

// ------------------------------------------------------------------
// Deposits
// ------------------------------------------------------------------

// assertUserCall requires the caller to be a direct user (EOA) call.
// This is the payment guard: unsafe.OriginSend() describes the whole
// transaction's send envelope, so only a direct user call may claim its
// coins as a deposit. A realm in between could otherwise credit someone
// else's attached coins to its own balance. IsUserCall (not IsUser) is
// the check: it also rejects maketx run ephemeral realms, which can
// consume the send envelope before calling this function.
func assertUserCall(cur realm) {
	if !cur.Previous().IsUserCall() {
		panic("caller must be a user")
	}
}

// Deposit credits the ugnot attached to this call to the caller's
// balance. Send the coins with the transaction's send envelope
// (gnokey maketx call ... -send 1000ugnot). Only ugnot is accepted;
// any other denom attached aborts the transaction.
func Deposit(cur realm) int64 {
	assertUserCall(cur)
	caller := cur.Previous().Address()
	return deposit(caller, unsafe.OriginSend())
}

// deposit is the testable core of Deposit: it validates the attached
// coins and credits the caller's balance. It takes the coins as an
// argument so tests can drive it without a send envelope.
func deposit(caller address, sent chain.Coins) int64 {
	for _, c := range sent {
		if c.Denom != Denom {
			panic("only ugnot can be deposited")
		}
	}
	amount := sent.AmountOf(Denom)
	if amount <= 0 {
		panic("deposit amount must be positive")
	}
	deposits[caller] += amount
	chain.Emit("Deposit", "payer", caller.String(), "amount", strconv.FormatInt(amount, 10))
	return deposits[caller]
}

// Withdraw returns amount ugnot of the caller's deposit to the caller's
// wallet. Only the depositor can withdraw their own balance.
func Withdraw(cur realm, amount int64) int64 {
	assertUserCall(cur)
	caller := cur.Previous().Address()
	return withdraw(cur, caller, amount)
}

// withdraw is the testable core of Withdraw: it debits the caller's
// tracked balance first, then sends the coins. If the send fails the
// whole transaction reverts, so the debit never sticks without payment.
func withdraw(cur realm, caller address, amount int64) int64 {
	if amount <= 0 {
		panic("withdraw amount must be positive")
	}
	if deposits[caller] < amount {
		panic("insufficient deposited balance")
	}
	deposits[caller] -= amount
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), caller, chain.NewCoins(chain.NewCoin(Denom, amount)))
	chain.Emit("Withdraw", "payer", caller.String(), "amount", strconv.FormatInt(amount, 10))
	return deposits[caller]
}

// DepositBalance returns the ugnot this realm holds for addr.
func DepositBalance(addr address) int64 {
	return deposits[addr]
}

// RealmBalance returns the ugnot this realm's address actually holds on
// the chain bank. It should equal the sum of all tracked deposits.
func RealmBalance() int64 {
	return banker.NewReadonlyBanker().GetCoin(chain.PackageAddress(pkgPath), Denom)
}

// ------------------------------------------------------------------
// Invoices
// ------------------------------------------------------------------

// CreateInvoice asks payer to pay payee amount ugnot, with a memo and a
// due date in the future. Anyone may create an invoice (typically the
// payee, or an agent acting for the payee). The payer is recorded but is
// not required to have deposited anything at creation time.
// It returns the new invoice id (its index in the invoice list).
func CreateInvoice(cur realm, payer, payee address, amount int64, memo string, dueDate int64) int {
	return createInvoice(payer, payee, amount, memo, dueDate)
}

// createInvoice is the testable core of CreateInvoice.
func createInvoice(payer, payee address, amount int64, memo string, dueDate int64) int {
	if payer == "" || payee == "" {
		panic("zero address")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	if dueDate <= time.Now().Unix() {
		panic("due date must be in the future")
	}
	id := len(invoices)
	invoices = append(invoices, Invoice{
		Payer:     payer,
		Payee:     payee,
		Amount:    amount,
		Memo:      memo,
		DueDate:   dueDate,
		Status:    StatusCreated,
		CreatedAt: time.Now().Unix(),
	})
	chain.Emit("InvoiceCreated", "id", strconv.Itoa(id), "payer", payer.String(), "payee", payee.String(), "amount", strconv.FormatInt(amount, 10))
	return id
}

// PayInvoice pays an invoice directly as its payer, drawing the amount
// from the payer's deposited balance and forwarding it to the payee.
func PayInvoice(cur realm, id int) {
	caller := cur.Previous().Address()
	payInvoice(cur, caller, id)
}

// payInvoice is the testable core of PayInvoice.
func payInvoice(cur realm, caller address, id int) {
	inv := mustCreatedInvoice(id)
	if caller != inv.Payer {
		panic("only the payer can pay this invoice")
	}
	settle(cur, inv.Payer, id, caller, false)
}

// PayInvoiceAsAgent pays an invoice as an authorized agent of the payer.
// The caller must hold an active allowance from the payer with enough
// remaining cap and an unexpired deadline. The spent amount is recorded
// before the coins move, so a re-entrant call cannot spend the same cap
// twice. The amount comes from the payer's deposited balance, never from
// the agent's own funds.
func PayInvoiceAsAgent(cur realm, id int) {
	caller := cur.Previous().Address()
	payInvoiceAsAgent(cur, caller, id)
}

// payInvoiceAsAgent is the testable core of PayInvoiceAsAgent.
func payInvoiceAsAgent(cur realm, agent address, id int) {
	inv := mustCreatedInvoice(id)
	allow := allowances[inv.Payer][agent]
	if !allow.Active {
		panic("agent not authorized")
	}
	if time.Now().Unix() > allow.Expiry {
		panic("allowance expired")
	}
	if allow.Spent+inv.Amount > allow.Cap {
		panic("allowance exceeded")
	}
	allow.Spent += inv.Amount
	allowances[inv.Payer][agent] = allow
	settle(cur, inv.Payer, id, agent, true)
}

// CancelInvoice cancels an invoice while it is still unpaid. Only the
// payee may cancel: they issued the request, so only they can withdraw
// it. A paid invoice can never be cancelled.
func CancelInvoice(cur realm, id int) {
	caller := cur.Previous().Address()
	cancelInvoice(caller, id)
}

// cancelInvoice is the testable core of CancelInvoice.
func cancelInvoice(caller address, id int) {
	inv := mustCreatedInvoice(id)
	if caller != inv.Payee {
		panic("only the payee can cancel this invoice")
	}
	inv.Status = StatusCancelled
	chain.Emit("InvoiceCancelled", "id", strconv.Itoa(id), "cancelledBy", caller.String())
}

// GetInvoice returns one invoice by id.
func GetInvoice(id int) Invoice {
	if id < 0 || id >= len(invoices) {
		panic("invoice not found")
	}
	return invoices[id]
}

// InvoiceCount returns the total number of invoices ever created.
func InvoiceCount() int {
	return len(invoices)
}

// ------------------------------------------------------------------
// Agent allowances
// ------------------------------------------------------------------

// AuthorizeAgent authorizes (or re-authorizes) an agent to pay the
// caller's invoices, with a spend cap and an expiry. Re-authorizing
// resets spent to zero and replaces the cap and expiry. Set a tight cap
// and a short expiry: the agent can never spend more than cap in total,
// and never after expiry, even if the owner forgets to revoke it.
func AuthorizeAgent(cur realm, agent address, cap int64, expiry int64) {
	caller := cur.Previous().Address()
	authorizeAgent(caller, agent, cap, expiry)
}

// authorizeAgent is the testable core of AuthorizeAgent.
func authorizeAgent(owner, agent address, cap int64, expiry int64) {
	if agent == "" {
		panic("zero address")
	}
	if cap <= 0 {
		panic("cap must be positive")
	}
	if expiry <= time.Now().Unix() {
		panic("expiry must be in the future")
	}
	if allowances[owner] == nil {
		allowances[owner] = map[address]AgentAllowance{}
	}
	allowances[owner][agent] = AgentAllowance{Cap: cap, Spent: 0, Expiry: expiry, Active: true}
	chain.Emit("AgentAuthorized", "owner", owner.String(), "agent", agent.String(), "cap", strconv.FormatInt(cap, 10), "expiry", strconv.FormatInt(expiry, 10))
}

// RevokeAgent revokes an agent immediately. Any in-flight payment after
// this call fails, and the cap can never be spent again unless the owner
// re-authorizes the agent.
func RevokeAgent(cur realm, agent address) {
	caller := cur.Previous().Address()
	revokeAgent(caller, agent)
}

// revokeAgent is the testable core of RevokeAgent.
func revokeAgent(owner, agent address) {
	allow, ok := allowances[owner][agent]
	if !ok || !allow.Active {
		panic("agent not authorized")
	}
	delete(allowances[owner], agent)
	chain.Emit("AgentRevoked", "owner", owner.String(), "agent", agent.String())
}

// GetAgentAllowance returns an owner's allowance for one agent. An
// allowance that was never granted (or was revoked) reads as all zeros
// with Active false.
func GetAgentAllowance(owner, agent address) AgentAllowance {
	return allowances[owner][agent]
}

// AgentRemaining returns the spendable amount left for an agent: zero
// when the allowance is inactive or expired, otherwise cap minus spent.
func AgentRemaining(owner, agent address) int64 {
	allow := allowances[owner][agent]
	if !allow.Active || time.Now().Unix() > allow.Expiry {
		return 0
	}
	return allow.Cap - allow.Spent
}

// ------------------------------------------------------------------
// Internal
// ------------------------------------------------------------------

// mustCreatedInvoice loads an invoice and requires it to still be
// awaiting payment.
func mustCreatedInvoice(id int) *Invoice {
	if id < 0 || id >= len(invoices) {
		panic("invoice not found")
	}
	inv := &invoices[id]
	if inv.Status == StatusPaid {
		panic("invoice already paid")
	}
	if inv.Status == StatusCancelled {
		panic("invoice already cancelled")
	}
	return inv
}

// settle moves the invoice amount from the payer's deposit to the payee
// and flips the invoice to Paid. It is shared by the direct and agent
// payment paths so the two can never drift. The deposit is debited and
// the status flipped before the coins move (checks-effects-interactions):
// if the coin send fails, the whole transaction reverts, so a failed
// payment never leaves a Paid invoice behind. The realm bank balance is
// checked explicitly first, so a shortfall fails here with a clear
// message instead of inside the native banker.
func settle(cur realm, payer address, id int, paidBy address, paidByAgent bool) {
	inv := &invoices[id]
	if deposits[payer] < inv.Amount {
		panic("insufficient deposited balance")
	}
	if banker.NewReadonlyBanker().GetCoin(cur.Address(), Denom) < inv.Amount {
		panic("insufficient realm balance")
	}
	deposits[payer] -= inv.Amount
	inv.Status = StatusPaid
	agentStr := "false"
	if paidByAgent {
		agentStr = "true"
	}
	chain.Emit("InvoicePaid", "id", strconv.Itoa(id), "payer", payer.String(), "payee", inv.Payee.String(), "amount", strconv.FormatInt(inv.Amount, 10), "paidBy", paidBy.String(), "paidByAgent", agentStr)
	banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
		cur.Address(), inv.Payee, chain.NewCoins(chain.NewCoin(Denom, inv.Amount)))
}

// ------------------------------------------------------------------
// Render (gnoweb)
// ------------------------------------------------------------------

// statusString renders an invoice status as a word.
func statusString(s int) string {
	switch s {
	case StatusCreated:
		return "Created"
	case StatusPaid:
		return "Paid"
	case StatusCancelled:
		return "Cancelled"
	default:
		return "Unknown"
	}
}

// pad6 left-pads a number with zeros to six digits (for the GNOT
// fractional part). fmt is not available in Gno, so this is manual.
func pad6(n int64) string {
	s := strconv.FormatInt(n, 10)
	for len(s) < 6 {
		s = "0" + s
	}
	return s
}

// formatGNOT renders an ugnot amount as GNOT with six decimals.
func formatGNOT(amount int64) string {
	whole := amount / UgnotPerGNOT
	frac := amount % UgnotPerGNOT
	if frac < 0 {
		frac = -frac
	}
	return strconv.FormatInt(whole, 10) + "." + pad6(frac)
}

// sanitizeCell escapes a free-form string for a markdown table cell.
// Render output is attacker-controlled input (a memo can contain anything),
// so table-breaking characters are neutralized instead of printed raw.
func sanitizeCell(s string) string {
	s = strings.Replace(s, "|", "/", -1)
	s = strings.Replace(s, "\n", " ", -1)
	s = strings.Replace(s, "\r", " ", -1)
	return s
}

// shortAddr shortens a g1 address for display.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:6] + "..." + s[len(s)-4:]
}

// Render shows the realm on gnoweb: what it is, the live totals, the
// most recent invoices, and how to use it.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# Payables\n\n")
	b.WriteString("Stablecoin invoices for humans and AI agents on Gno.land. ")
	b.WriteString("A payer deposits GNOT, anyone creates an invoice asking them to pay, ")
	b.WriteString("and the payer — or an agent they authorized with a spend cap and an ")
	b.WriteString("expiry — settles it from the deposit. An agent can never spend more ")
	b.WriteString("than its cap, never after its expiry, and the owner can revoke it ")
	b.WriteString("at any time.\n\n")
	b.WriteString("This is a port of the Aevum PayablesAgent (Solidity). Gno has no ")
	b.WriteString("ERC-20 transferFrom, so unlike the Solidity version this realm ")
	b.WriteString("holds deposits in escrow: payers deposit first, then pay from ")
	b.WriteString("their balance. The invoice lifecycle and the allowance semantics ")
	b.WriteString("(cap, spent, expiry, revoke) are identical.\n\n")

	paid := 0
	totalVolume := int64(0)
	for i := range invoices {
		if invoices[i].Status == StatusPaid {
			paid++
			totalVolume += invoices[i].Amount
		}
	}
	totalDeposited := int64(0)
	for _, v := range deposits {
		totalDeposited += v
	}
	b.WriteString("## Totals\n\n")
	b.WriteString("- Invoices: " + strconv.Itoa(len(invoices)) + " (" + strconv.Itoa(paid) + " paid)\n")
	b.WriteString("- Volume settled: " + formatGNOT(totalVolume) + " GNOT\n")
	b.WriteString("- Deposits held: " + formatGNOT(totalDeposited) + " GNOT\n")
	b.WriteString("- Realm bank balance: " + formatGNOT(RealmBalance()) + " GNOT\n")
	b.WriteString("\n")

	b.WriteString("## Invoices (most recent first)\n\n")
	if len(invoices) == 0 {
		b.WriteString("No invoices yet.\n\n")
	} else {
		b.WriteString("| ID | Payer | Payee | Amount | Status | Memo |\n")
		b.WriteString("|---:|---|---|---:|---|---|\n")
		shown := 0
		for i := len(invoices) - 1; i >= 0 && shown < 20; i-- {
			inv := invoices[i]
			b.WriteString("| " + strconv.Itoa(i) + " | " + shortAddr(inv.Payer) + " | " + shortAddr(inv.Payee) + " | " + formatGNOT(inv.Amount) + " GNOT | " + statusString(inv.Status) + " | " + sanitizeCell(inv.Memo) + " |\n")
			shown++
		}
		b.WriteString("\n")
	}

	b.WriteString("## How to use (gnokey, testnet onyx-1)\n\n")
	b.WriteString("```\n")
	b.WriteString("# 1. Deposit GNOT into the realm\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + pkgPath + "\" -func Deposit \\\n")
	b.WriteString("  -send 1000000ugnot -gas-fee 2000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <key>\n\n")
	b.WriteString("# 2. Create an invoice (payee asks payer for 0.5 GNOT)\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + pkgPath + "\" -func CreateInvoice \\\n")
	b.WriteString("  -args <payer-g1> -args <payee-g1> -args 500000 -args \"API credits\" -args <due-unix> \\\n")
	b.WriteString("  -gas-fee 2000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <key>\n\n")
	b.WriteString("# 3a. Pay it directly (as the payer)\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + pkgPath + "\" -func PayInvoice -args 0 \\\n")
	b.WriteString("  -gas-fee 2000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <key>\n\n")
	b.WriteString("# 3b. Or authorize an agent, then let the agent pay\n")
	b.WriteString("gnokey maketx call -pkgpath \"" + pkgPath + "\" -func AuthorizeAgent \\\n")
	b.WriteString("  -args <agent-g1> -args 1000000 -args <expiry-unix> \\\n")
	b.WriteString("  -gas-fee 2000ugnot -gas-wanted 2000000 \\\n")
	b.WriteString("  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 <key>\n")
	b.WriteString("```\n")
	return b.String()
}
