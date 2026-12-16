package vault

import (
	"chain"
	"chain/runtime"
	"crypto/sha256"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/p/g19uas8z74emcj524csnt8ldpnwu2nltfa67t97x/lockr/v3/avl"
)

const (
	MaxPolicyListEntries       = 16
	MainnetRecoveryDelayBlocks = 17280 // ~24h timelock on gnoland-1 mainnet
	MinMainnetRecoveryDelay    = 100
)

// AccountPolicy defines trustless on-chain spending and security guardrails
// enforced directly by the vault realm across Passkey, Batch, Relayed, GRC20, and Session transfers.
type AccountPolicy struct {
	MaxPerTxUgnot       int64
	Allowlist           []address
	AllowlistMap        map[string]bool
	Denylist            []address
	DenylistMap         map[string]bool
	RecoveryDelayBlocks int64
	Paused              bool
}

var accountPoliciesTree *avl.Tree // accountID -> *AccountPolicy

func ensurePolicyTree() {
	if accountPoliciesTree == nil {
		accountPoliciesTree = avl.NewTree()
	}
}

func resetPolicyState() {
	accountPoliciesTree = avl.NewTree()
}

func getPolicy(id string) *AccountPolicy {
	if accountPoliciesTree == nil {
		return nil
	}
	v, ok := accountPoliciesTree.Get(id)
	if !ok || v == nil {
		return nil
	}
	return v.(*AccountPolicy)
}

func effectiveRecoveryDelay(id string) int64 {
	if pol := getPolicy(id); pol != nil && pol.RecoveryDelayBlocks > 0 {
		return pol.RecoveryDelayBlocks
	}
	if runtime.ChainID() == "gnoland-1" {
		return MainnetRecoveryDelayBlocks
	}
	return RecoveryDelayBlocks
}

func parseOptionalAddressList(field, csv string) ([]address, map[string]bool, string) {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil, nil, ""
	}
	parts := strings.Split(trimmed, ",")
	if len(parts) > MaxPolicyListEntries {
		panic(field + " exceeds maximum " + strconv.Itoa(MaxPolicyListEntries) + " entries")
	}
	list := make([]address, 0, len(parts))
	lookup := make(map[string]bool, len(parts))
	norm := make([]string, 0, len(parts))
	for _, raw := range parts {
		s := strings.TrimSpace(raw)
		if s == "" {
			continue
		}
		a := address(s)
		if !a.IsValid() {
			panic("invalid address in " + field + ": " + s)
		}
		as := a.String()
		if lookup[as] {
			continue
		}
		lookup[as] = true
		list = append(list, a)
		norm = append(norm, as)
	}
	return list, lookup, strings.Join(norm, ",")
}

func policyChallenge(accountID string, nonce uint64, maxPerTxUgnot int64, normAllow, normDeny string, recoveryDelayBlocks int64, paused bool) [32]byte {
	pauseFlag := "0"
	if paused {
		pauseFlag = "1"
	}
	msg := domainPrefix() + "set_policy:" + accountID + ":" +
		strconv.FormatUint(nonce, 10) + ":" +
		strconv.FormatInt(maxPerTxUgnot, 10) + ":" +
		normAllow + ":" +
		normDeny + ":" +
		strconv.FormatInt(recoveryDelayBlocks, 10) + ":" +
		pauseFlag
	return sha256.Sum256([]byte(msg))
}

// ComputePolicyChallengeHex returns the exact 32-byte hex challenge for SetAccountPolicy.
func ComputePolicyChallengeHex(
	accountID string,
	maxPerTxUgnot int64,
	allowlistCSV string,
	denylistCSV string,
	recoveryDelayBlocks int64,
	paused bool,
) string {
	acct := mustGetAccount(validateAccountID(accountID))
	_, _, normAllow := parseOptionalAddressList("allowlist", allowlistCSV)
	_, _, normDeny := parseOptionalAddressList("denylist", denylistCSV)
	ch := policyChallenge(acct.ID, acct.Nonce, maxPerTxUgnot, normAllow, normDeny, recoveryDelayBlocks, paused)
	return hex.EncodeToString(ch[:])
}

// SetAccountPolicy configures trustless on-chain guardrails for accountID, authorized by hardware Passkey.
// Even delegated Ed25519 session keys and relayers cannot bypass these rules.
func SetAccountPolicy(
	cur realm,
	accountID string,
	maxPerTxUgnot int64,
	allowlistCSV string,
	denylistCSV string,
	recoveryDelayBlocks int64,
	paused bool,
	authDataHex string,
	clientDataJSON string,
	sigHex string,
) {
	id := validateAccountID(accountID)
	acct := mustGetAccount(id)
	if maxPerTxUgnot < 0 {
		panic("maxPerTxUgnot cannot be negative")
	}
	if recoveryDelayBlocks < 0 {
		panic("recoveryDelayBlocks cannot be negative")
	}
	if recoveryDelayBlocks > 0 {
		minDelay := int64(RecoveryDelayBlocks)
		if runtime.ChainID() == "gnoland-1" {
			minDelay = MinMainnetRecoveryDelay
		}
		if recoveryDelayBlocks < minDelay {
			panic("recoveryDelayBlocks below minimum safe threshold")
		}
	}

	allowList, allowMap, normAllow := parseOptionalAddressList("allowlist", allowlistCSV)
	denyList, denyMap, normDeny := parseOptionalAddressList("denylist", denylistCSV)
	for _, a := range allowList {
		if denyMap != nil && denyMap[a.String()] {
			panic("address cannot be in both allowlist and denylist: " + a.String())
		}
	}

	ch := policyChallenge(acct.ID, acct.Nonce, maxPerTxUgnot, normAllow, normDeny, recoveryDelayBlocks, paused)
	signerTag := verifyAccountPasskey(acct, ch[:], authDataHex, clientDataJSON, sigHex)

	ensurePolicyTree()
	accountPoliciesTree.Set(id, &AccountPolicy{
		MaxPerTxUgnot:       maxPerTxUgnot,
		Allowlist:           allowList,
		AllowlistMap:        allowMap,
		Denylist:            denyList,
		DenylistMap:         denyMap,
		RecoveryDelayBlocks: recoveryDelayBlocks,
		Paused:              paused,
	})

	acct.Nonce++
	appendAudit(
		acct,
		"PolicyUpdated",
		"maxPerTx="+strconv.FormatInt(maxPerTxUgnot, 10)+" allow="+strconv.Itoa(len(allowList))+" deny="+strconv.Itoa(len(denyList))+" paused="+strconv.FormatBool(paused),
		signerTag,
	)

	chain.Emit(
		"AccountPolicyUpdated",
		"accountId", id,
		"maxPerTxUgnot", strconv.FormatInt(maxPerTxUgnot, 10),
		"allowlistCount", strconv.Itoa(len(allowList)),
		"denylistCount", strconv.Itoa(len(denyList)),
		"recoveryDelayBlocks", strconv.FormatInt(effectiveRecoveryDelay(id), 10),
		"paused", strconv.FormatBool(paused),
		"signer", signerTag,
	)
}

// evaluatePolicy checks whether a transfer to toAddr for amountUgnot satisfies on-chain policy.
// Pass amountUgnot == 0 for non-GNOT asset checks (enforces paused, denylist, and allowlist).
func evaluatePolicy(accountID string, toAddr address, amountUgnot int64) string {
	pol := getPolicy(accountID)
	if pol == nil {
		return ""
	}
	if pol.Paused {
		return "account is paused by on-chain policy"
	}
	target := toAddr.String()
	if pol.DenylistMap != nil && pol.DenylistMap[target] {
		return "recipient is blocked by on-chain denylist"
	}
	if len(pol.Allowlist) > 0 && (pol.AllowlistMap == nil || !pol.AllowlistMap[target]) {
		return "recipient is not in on-chain allowlist"
	}
	if amountUgnot > 0 && pol.MaxPerTxUgnot > 0 && amountUgnot > pol.MaxPerTxUgnot {
		return "amount exceeds on-chain maxPerTxUgnot policy (" + strconv.FormatInt(pol.MaxPerTxUgnot, 10) + " ugnot)"
	}
	return ""
}

func enforceAccountPolicy(accountID string, toAddr address, amountUgnot int64) {
	if reason := evaluatePolicy(accountID, toAddr, amountUgnot); reason != "" {
		panic("policy violation: " + reason)
	}
}

// CheckTransferPolicy is a read-only on-chain dry-run simulator for policy enforcement.
// Returns "OK" or "BLOCKED: <reason>".
func CheckTransferPolicy(accountID, toAddrStr string, amountUgnot int64) string {
	id := validateAccountID(accountID)
	mustGetAccount(id)
	toAddr := address(strings.TrimSpace(toAddrStr))
	if !toAddr.IsValid() {
		return "BLOCKED: invalid recipient address"
	}
	if reason := evaluatePolicy(id, toAddr, amountUgnot); reason != "" {
		return "BLOCKED: " + reason
	}
	return "OK"
}

// GetAccountPolicyJSON returns the active on-chain policy configuration as JSON.
func GetAccountPolicyJSON(accountID string) string {
	id := validateAccountID(accountID)
	mustGetAccount(id)
	pol := getPolicy(id)
	maxPerTx := int64(0)
	paused := false
	allowParts := make([]string, 0)
	denyParts := make([]string, 0)
	if pol != nil {
		maxPerTx = pol.MaxPerTxUgnot
		paused = pol.Paused
		for _, a := range pol.Allowlist {
			allowParts = append(allowParts, `"`+a.String()+`"`)
		}
		for _, a := range pol.Denylist {
			denyParts = append(denyParts, `"`+a.String()+`"`)
		}
	}
	return `{"accountId":"` + id +
		`","maxPerTxUgnot":` + strconv.FormatInt(maxPerTx, 10) +
		`,"allowlist":[` + strings.Join(allowParts, ",") +
		`],"denylist":[` + strings.Join(denyParts, ",") +
		`],"recoveryDelayBlocks":` + strconv.FormatInt(effectiveRecoveryDelay(id), 10) +
		`,"paused":` + strconv.FormatBool(paused) + `}`
}
