package vault

import (
	"chain"
	"chain/banker"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x/lockr/v3/avl"
	"gno.land/r/g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x/lockr/v2/lkr_token"
)

// lkrBalancesTree tracks each Passkey Smart Account's GRC20 LKR token custody in O(log N) AVL storage.
var lkrBalancesTree *avl.Tree

func ensureLKRBalances() {
	if lkrBalancesTree == nil {
		lkrBalancesTree = avl.NewTree()
	}
}

func resetV2State() {
	lkrBalancesTree = avl.NewTree()
}

func getLKR(id string) int64 {
	if lkrBalancesTree == nil {
		return 0
	}
	v, ok := lkrBalancesTree.Get(id)
	if !ok || v == nil {
		return 0
	}
	return v.(int64)
}

func setLKR(id string, bal int64) {
	ensureLKRBalances()
	if bal <= 0 {
		lkrBalancesTree.Remove(id)
		return
	}
	lkrBalancesTree.Set(id, bal)
}

// GetLKRBalance returns the GRC20 LKR balance (micro-LKR, 6 decimals) held by accountID.
func GetLKRBalance(accountID string) int64 {
	id := validateAccountID(accountID)
	return getLKR(id)
}

// FaucetLKRToAccount mints testnet GRC20 LKR tokens directly into a Passkey Smart Account
// via cross-realm call to r/lockr/v2/lkr_token for instant Passkey GRC20 demos.
func FaucetLKRToAccount(cur realm, accountID string, amount int64) {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	if amount <= 0 || amount > 1_000_000_000 {
		panic("faucet amount must be between 1 and 1000000000")
	}
	ensureLKRBalances()
	lkr_token.Faucet(cross(cur), cur.Address(), amount)
	setLKR(id, getLKR(id)+amount)
	appendAudit(acct, "GRC20Faucet", strconv.FormatInt(amount, 10)+" micro-LKR credited", "faucet")
}

// DepositLKR pulls pre-approved GRC20 LKR tokens from the caller into accountID's vault custody.
func DepositLKR(cur realm, accountID string, amount int64) {
	if !cur.Previous().IsUserCall() {
		panic("direct user call required")
	}
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	caller := cur.Previous().Address()
	ensureLKRBalances()
	if err := lkr_token.TransferFrom(cross(cur), caller, cur.Address(), amount); err != nil {
		panic("GRC20 TransferFrom failed: " + err.Error())
	}
	setLKR(id, getLKR(id)+amount)
	appendAudit(acct, "GRC20Deposit", strconv.FormatInt(amount, 10)+" micro-LKR from "+caller.String(), "deposit")
}

func lkrTransferChallenge(accountID string, nonce uint64, toAddr string, amount int64, memo string) [32]byte {
	payload := domainPrefix() + "grc20_transfer:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":LKR:" + toAddr + ":" +
		strconv.FormatInt(amount, 10) + ":" + memo
	return sha256.Sum256([]byte(payload))
}

// ComputeLKRTransferChallengeHex returns the exact 32-byte hex challenge for a Passkey GRC20 LKR transfer.
func ComputeLKRTransferChallengeHex(accountID, toAddrStr string, amount int64, memo string) string {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	ch := lkrTransferChallenge(acct.ID, acct.Nonce, strings.TrimSpace(toAddrStr), amount, memo)
	return hex.EncodeToString(ch[:])
}

// ExecuteLKRTransfer executes a cross-realm GRC20 LKR token transfer authorized purely by Passkey.
func ExecuteLKRTransfer(
	cur realm,
	accountID string,
	toAddrStr string,
	amount int64,
	memo string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	toAddr := address(strings.TrimSpace(toAddrStr))
	if !toAddr.IsValid() {
		panic("invalid recipient address")
	}
	if amount <= 0 {
		panic("amount must be positive")
	}
	enforceAccountPolicy(acct.ID, toAddr, 0)
	ensureLKRBalances()
	curLKR := getLKR(id)
	if curLKR < amount {
		panic("insufficient LKR balance in vault")
	}

	ch := lkrTransferChallenge(acct.ID, acct.Nonce, toAddr.String(), amount, memo)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	setLKR(id, curLKR-amount)
	acct.TxCount++
	totalTxCount++

	if err := lkr_token.Transfer(cross(cur), toAddr, amount); err != nil {
		panic("GRC20 Transfer failed: " + err.Error())
	}

	appendAudit(acct, "GRC20Transfer", strconv.FormatInt(amount, 10)+" micro-LKR -> "+toAddr.String(), signerTag)
	chain.Emit(
		"PasskeyGRC20TransferExecuted",
		"accountId", id,
		"symbol", "LKR",
		"to", toAddr.String(),
		"amount", strconv.FormatInt(amount, 10),
		"signer", signerTag,
	)
}

func actionChallenge(accountID string, nonce uint64, callerRealm, actionScope, payloadHex string) [32]byte {
	payload := domainPrefix() + "action:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" + callerRealm + ":" + actionScope + ":" + payloadHex
	return sha256.Sum256([]byte(payload))
}

// ComputeActionChallengeHex computes the domain- and realm-bound challenge for AuthorizeAction.
func ComputeActionChallengeHex(accountID, callerRealm, actionScope, payloadHex string) string {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	ch := actionChallenge(acct.ID, acct.Nonce, strings.TrimSpace(callerRealm), strings.TrimSpace(actionScope), strings.TrimSpace(payloadHex))
	return hex.EncodeToString(ch[:])
}

// AuthorizeAction is a universal cross-realm Passkey authorization hook.
// Any third-party Gno realm (DAO, DEX, NFT, DeFi) can call vault.AuthorizeAction(cross(cur), ...)
// in 1 line to verify a hardware Passkey signature bound cryptographically to cur.Previous().PkgPath().
func AuthorizeAction(
	cur realm,
	accountID string,
	actionScope string,
	payloadHex string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) bool {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	scope := validateSafeMeta("actionScope", actionScope)
	callerRealm := cur.Previous().PkgPath()
	if callerRealm == "" {
		callerRealm = cur.Previous().Address().String()
	}

	ch := actionChallenge(acct.ID, acct.Nonce, callerRealm, scope, strings.TrimSpace(payloadHex))
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	acct.TxCount++
	totalTxCount++

	appendAudit(acct, "ActionAuthorized", scope+" @ "+callerRealm, signerTag)
	chain.Emit(
		"PasskeyActionAuthorized",
		"accountId", id,
		"callerRealm", callerRealm,
		"scope", scope,
		"signer", signerTag,
	)
	return true
}

func relayedTransferChallenge(accountID string, nonce uint64, toAddr string, amountUgnot, relayerFeeUgnot int64, memo string) [32]byte {
	payload := domainPrefix() + "relayed_transfer:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" + toAddr + ":" +
		strconv.FormatInt(amountUgnot, 10) + ":" + strconv.FormatInt(relayerFeeUgnot, 10) + ":" + memo
	return sha256.Sum256([]byte(payload))
}

// ComputeRelayedTransferChallengeHex returns the challenge for a gasless relayed transfer with atomic relayer fee reimbursement.
func ComputeRelayedTransferChallengeHex(accountID, toAddrStr string, amountUgnot, relayerFeeUgnot int64, memo string) string {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	ch := relayedTransferChallenge(acct.ID, acct.Nonce, strings.TrimSpace(toAddrStr), amountUgnot, relayerFeeUgnot, memo)
	return hex.EncodeToString(ch[:])
}

// ExecuteTransferWithRelayerFee implements EIP-4337-style gasless Account Abstraction:
// atomically transfers amountUgnot to recipient AND reimburses relayerFeeUgnot to cur.Previous().Address().
func ExecuteTransferWithRelayerFee(
	cur realm,
	accountID string,
	toAddrStr string,
	amountUgnot int64,
	relayerFeeUgnot int64,
	memo string,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct, ok := getAccount(id)
	if !ok {
		panic("account not found")
	}
	toAddr := address(strings.TrimSpace(toAddrStr))
	if !toAddr.IsValid() {
		panic("invalid recipient address")
	}
	if amountUgnot <= 0 || relayerFeeUgnot < 0 {
		panic("invalid transfer or relayer fee amount")
	}
	enforceAccountPolicy(acct.ID, toAddr, amountUgnot)
	totalDebit := amountUgnot + relayerFeeUgnot
	if totalDebit < amountUgnot || acct.BalanceUgnot < totalDebit {
		panic("insufficient vault balance for transfer + relayer fee")
	}

	ch := relayedTransferChallenge(acct.ID, acct.Nonce, toAddr.String(), amountUgnot, relayerFeeUgnot, memo)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	acct.Nonce++
	acct.BalanceUgnot -= totalDebit
	acct.TxCount++
	totalTxCount++
	totalVolUgnot += amountUgnot

	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), toAddr, chain.NewCoins(chain.NewCoin(DefaultDenom, amountUgnot)))
	relayer := cur.Previous().Address()
	if relayerFeeUgnot > 0 && relayer.IsValid() {
		b.SendCoins(cur.Address(), relayer, chain.NewCoins(chain.NewCoin(DefaultDenom, relayerFeeUgnot)))
	}

	appendAudit(acct, "RelayedTransfer", strconv.FormatInt(amountUgnot, 10)+" ugnot (fee "+strconv.FormatInt(relayerFeeUgnot, 10)+") -> "+toAddr.String(), signerTag)
	chain.Emit(
		"PasskeyRelayedTransferExecuted",
		"accountId", id,
		"to", toAddr.String(),
		"amountUgnot", strconv.FormatInt(amountUgnot, 10),
		"relayer", relayer.String(),
		"relayerFeeUgnot", strconv.FormatInt(relayerFeeUgnot, 10),
		"signer", signerTag,
	)
}
