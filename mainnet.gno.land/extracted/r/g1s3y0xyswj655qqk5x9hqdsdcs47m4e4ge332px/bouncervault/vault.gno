// Package bouncervault is the Protected Vault reference integration for BOUNCER.
//
// Every transfer is authorized by the BOUNCER realm before coins move.
// Immediate transfers authorize, debit, pay, and confirm execution in one
// transaction. High-risk transfers lock funds while approvals are collected.
package bouncervault

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	bouncer "gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/bouncer"
)

const (
	vaultPath         = "gno.land/r/g1s3y0xyswj655qqk5x9hqdsdcs47m4e4ge332px/bouncervault"
	transferAction    = "vault.transfer"
	maxRequestIDBytes = 96
)

type pendingTransfer struct {
	requestID     string
	owner         address
	recipient     address
	amountUgnot   int64
	createdHeight int64
	createdUnix   int64
}

type historyRecord struct {
	requestID   string
	owner       address
	recipient   address
	amountUgnot int64
	decision    string
	status      string
	reason      string
	height      int64
	unix        int64
}

var (
	availableBalances map[address]int64
	lockedBalances    map[address]int64
	pending           map[string]*pendingTransfer
	pendingOrder      []string
	history           []*historyRecord

	statDeposits       int64
	statDepositedUgnot int64
	statExecuted       int64
	statExecutedUgnot  int64
	statBlocked        int64
	statCancelled      int64
)

func init() {
	availableBalances = make(map[address]int64)
	lockedBalances = make(map[address]int64)
	pending = make(map[string]*pendingTransfer)
}

// Deposit credits ugnot attached to a direct user call to the caller's vault
// ledger balance. Coins sent directly to the realm address are not credited.
func Deposit(cur realm) string {
	owner := requireDirectUser(cur)
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != "ugnot" || sent[0].Amount <= 0 {
		panic("deposit requires a positive ugnot amount and no other denoms")
	}
	amount := sent[0].Amount
	if amount > (int64(1)<<62)-availableBalances[owner] {
		panic("deposit would overflow vault ledger")
	}
	availableBalances[owner] += amount
	statDeposits++
	statDepositedUgnot += amount
	chain.Emit("VaultDeposit", "owner", owner.String(), "amount_ugnot", strconv.Itoa(int(amount)), "available_ugnot", strconv.Itoa(int(availableBalances[owner])))
	return BalanceJSON(owner)
}

// RequestTransfer asks BOUNCER to authorize a transfer from the caller's
// available vault balance. ALLOW executes atomically in this transaction.
// REQUIRE_APPROVAL locks the funds. BLOCK moves nothing.
func RequestTransfer(cur realm, requestID string, recipient address, amountUgnot int64) string {
	owner := requireDirectUser(cur)
	validateTransfer(requestID, recipient, amountUgnot)
	if availableBalances[owner] < amountUgnot {
		panic("insufficient available vault balance")
	}
	if _, exists := pending[pendingKey(owner, requestID)]; exists {
		panic("duplicate pending request ID")
	}
	requireVaultCoins(cur, amountUgnot)

	result := bouncer.AuthorizeAndReserve(cross(cur), requestID, owner, transferAction, recipient, amountUgnot, "Protected Vault transfer")
	decision := extractJSONStringField(result, "decision")
	status := extractJSONStringField(result, "status")
	reason := extractJSONStringField(result, "reason")

	switch decision {
	case bouncer.DecisionAllow:
		availableBalances[owner] -= amountUgnot
		sendUgnot(cur, recipient, amountUgnot)
		bouncer.MarkExecuted(cross(cur), requestID, owner)
		statExecuted++
		statExecutedUgnot += amountUgnot
		appendHistory(requestID, owner, recipient, amountUgnot, decision, bouncer.StatusExecuted, reason)
	case bouncer.DecisionRequireApproval:
		availableBalances[owner] -= amountUgnot
		lockedBalances[owner] += amountUgnot
		key := pendingKey(owner, requestID)
		pending[key] = &pendingTransfer{
			requestID:     requestID,
			owner:         owner,
			recipient:     recipient,
			amountUgnot:   amountUgnot,
			createdHeight: runtime.ChainHeight(),
			createdUnix:   time.Now().Unix(),
		}
		pendingOrder = append(pendingOrder, key)
		appendHistory(requestID, owner, recipient, amountUgnot, decision, status, reason)
	default:
		statBlocked++
		appendHistory(requestID, owner, recipient, amountUgnot, bouncer.DecisionBlock, bouncer.StatusBlocked, reason)
	}

	chain.Emit("VaultTransferDecision", "request_id", requestID, "owner", owner.String(), "recipient", recipient.String(), "amount_ugnot", strconv.Itoa(int(amountUgnot)), "decision", decision, "status", status)
	return result
}

// ExecuteApproved executes a fully approved pending transfer. Anyone may call
// it because the owner, recipient, and amount are fixed and BOUNCER rechecks
// current policy state before consumption.
func ExecuteApproved(cur realm, owner address, requestID string) string {
	requireDirectUser(cur)
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if !isValidRequestID(requestID) {
		panic("invalid request ID")
	}
	key := pendingKey(owner, requestID)
	p, exists := pending[key]
	if !exists {
		panic("pending transfer not found")
	}
	requireVaultCoins(cur, p.amountUgnot)

	result := bouncer.ConsumeApproved(cross(cur), requestID, owner, transferAction, p.recipient, p.amountUgnot)
	decision := extractJSONStringField(result, "decision")
	status := extractJSONStringField(result, "status")
	reason := extractJSONStringField(result, "reason")

	if decision == bouncer.DecisionAllow && status == bouncer.StatusExecuted {
		delete(pending, key)
		lockedBalances[owner] -= p.amountUgnot
		sendUgnot(cur, p.recipient, p.amountUgnot)
		statExecuted++
		statExecutedUgnot += p.amountUgnot
		appendHistory(requestID, owner, p.recipient, p.amountUgnot, decision, status, reason)
		chain.Emit("VaultApprovedTransferExecuted", "request_id", requestID, "owner", owner.String(), "recipient", p.recipient.String(), "amount_ugnot", strconv.Itoa(int(p.amountUgnot)))
		return result
	}

	if status == bouncer.StatusExpired || status == bouncer.StatusRejected || status == bouncer.StatusCancelled {
		unlockPending(key, p, status, reason)
	}
	appendHistory(requestID, owner, p.recipient, p.amountUgnot, bouncer.DecisionBlock, status, reason)
	statBlocked++
	return result
}

// CancelPending cancels the caller's pending transfer and unlocks the funds.
func CancelPending(cur realm, requestID string) string {
	owner := requireDirectUser(cur)
	if !isValidRequestID(requestID) {
		panic("invalid request ID")
	}
	key := pendingKey(owner, requestID)
	p, exists := pending[key]
	if !exists {
		panic("pending transfer not found")
	}

	status := bouncerStatus(owner, requestID)
	result := ""
	if status == bouncer.StatusPendingApproval || status == bouncer.StatusApproved {
		result = bouncer.CancelAuthorization(cross(cur), requestID, owner)
		status = extractJSONStringField(result, "status")
	} else if status != bouncer.StatusRejected && status != bouncer.StatusExpired && status != bouncer.StatusCancelled {
		panic("pending transfer cannot be cancelled in BOUNCER state " + status)
	}

	unlockPending(key, p, status, "pending transfer unlocked")
	statCancelled++
	chain.Emit("VaultPendingCancelled", "request_id", requestID, "owner", owner.String(), "amount_ugnot", strconv.Itoa(int(p.amountUgnot)), "status", status)
	if result != "" {
		return result
	}
	return BalanceJSON(owner)
}

// SyncPending unlocks a pending transfer after BOUNCER records rejection,
// expiry, or cancellation. Anyone may call it because funds return only to
// the fixed owner ledger balance.
func SyncPending(cur realm, owner address, requestID string) string {
	requireDirectUser(cur)
	if !owner.IsValid() {
		panic("invalid owner address")
	}
	if !isValidRequestID(requestID) {
		panic("invalid request ID")
	}
	key := pendingKey(owner, requestID)
	p, exists := pending[key]
	if !exists {
		panic("pending transfer not found")
	}
	bouncer.ExpireRequest(cross(cur), owner, vaultPath, requestID)
	status := bouncerStatus(owner, requestID)
	if status == bouncer.StatusRejected || status == bouncer.StatusExpired || status == bouncer.StatusCancelled {
		unlockPending(key, p, status, "pending transfer unlocked after BOUNCER state sync")
		chain.Emit("VaultPendingSynced", "request_id", requestID, "owner", owner.String(), "status", status)
	}
	return BalanceJSON(owner)
}

func unlockPending(key string, p *pendingTransfer, status, reason string) {
	delete(pending, key)
	lockedBalances[p.owner] -= p.amountUgnot
	availableBalances[p.owner] += p.amountUgnot
	appendHistory(p.requestID, p.owner, p.recipient, p.amountUgnot, bouncer.DecisionBlock, status, reason)
}

func bouncerStatus(owner address, requestID string) string {
	result := bouncer.RequestJSON(owner, vaultPath, requestID)
	if result == "null" {
		panic("BOUNCER request not found")
	}
	return extractJSONStringField(result, "status")
}

func requireDirectUser(cur realm) address {
	prev := cur.Previous()
	if !prev.IsUserCall() {
		panic("direct user call required")
	}
	owner := prev.Address()
	if !owner.IsValid() {
		panic("invalid caller address")
	}
	return owner
}

func validateTransfer(requestID string, recipient address, amountUgnot int64) {
	if !isValidRequestID(requestID) {
		panic("invalid request ID")
	}
	if !recipient.IsValid() {
		panic("invalid recipient address")
	}
	if amountUgnot <= 0 {
		panic("transfer amount must be positive")
	}
}

func isValidRequestID(requestID string) bool {
	if len(requestID) == 0 || len(requestID) > maxRequestIDBytes {
		return false
	}
	for i := 0; i < len(requestID); i++ {
		c := requestID[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-' || c == ':'
		if !ok {
			return false
		}
	}
	return true
}

func pendingKey(owner address, requestID string) string {
	return owner.String() + "|" + requestID
}

func requireVaultCoins(cur realm, amountUgnot int64) {
	balance := banker.NewReadonlyBanker().GetCoin(cur.Address(), "ugnot")
	if balance < amountUgnot {
		panic("vault realm coin balance is below ledger transfer amount")
	}
}

func sendUgnot(cur realm, recipient address, amountUgnot int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), recipient, chain.Coins{{Denom: "ugnot", Amount: amountUgnot}})
}

func appendHistory(requestID string, owner, recipient address, amountUgnot int64, decision, status, reason string) {
	history = append(history, &historyRecord{
		requestID:   requestID,
		owner:       owner,
		recipient:   recipient,
		amountUgnot: amountUgnot,
		decision:    decision,
		status:      status,
		reason:      reason,
		height:      runtime.ChainHeight(),
		unix:        time.Now().Unix(),
	})
}

func extractJSONStringField(json, field string) string {
	needle := "\"" + field + "\":\""
	start := strings.Index(json, needle)
	if start < 0 {
		return ""
	}
	start += len(needle)
	var b strings.Builder
	escaped := false
	for i := start; i < len(json); i++ {
		c := json[i]
		if escaped {
			switch c {
			case 'n':
				b.WriteByte('\n')
			case 'r':
				b.WriteByte('\r')
			case 't':
				b.WriteByte('\t')
			default:
				b.WriteByte(c)
			}
			escaped = false
			continue
		}
		if c == '\\' {
			escaped = true
			continue
		}
		if c == '"' {
			return b.String()
		}
		b.WriteByte(c)
	}
	return ""
}
