package ward

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"time"
)

// validateAndConsumeChain performs a two-phase atomic check-and-commit along
// the ENTIRE capability ancestry chain (leaf -> ... -> root):
//   - Phase 1 verifies EVERY invariant without mutating any state.
//   - Phase 2 commits token-bucket consumption and lifetime spend across the
//     leaf AND all ancestors so sibling sub-agents can never combine to breach
//     their parent's burst bucket or lifetime ceiling.
func validateAndConsumeChain(
	v *Vault,
	leaf *CapNode,
	callerPkgPath string,
	isCrossRealm bool,
	funcName string,
	amount int64,
	requireVaultBalance bool,
	nowUnix int64,
) (bool, string, string) {
	if v.frozen {
		return false, OutcomeBlockedFrozen, "vault is frozen: " + v.freezeReason
	}
	if amount <= 0 {
		return false, OutcomeBlockedPerTx, "amount must be positive"
	}

	chainNodes := collectChain(leaf)
	if len(chainNodes) == 0 {
		return false, OutcomeBlockedRevoked, "empty capability chain"
	}

	// Phase 1: Pure validation pass across the entire ancestry chain.
	for _, n := range chainNodes {
		capTag := "#" + strconv.FormatUint(n.id, 10)
		if n.status == StatusRevoked {
			return false, OutcomeBlockedRevoked, "capability " + capTag + " is revoked"
		}
		if n.caveat.IsExpired(nowUnix) {
			return false, OutcomeBlockedExpired, "capability " + capTag + " expired at unix " + strconv.FormatInt(n.caveat.ExpiresAtUnix, 10)
		}
		if isCrossRealm {
			if !n.caveat.AllowsExternalRealm(callerPkgPath) {
				return false, OutcomeBlockedScope, "realm '" + callerPkgPath + "' outside scope of cap " + capTag + " ('" + n.caveat.TargetRealm + "')"
			}
		} else {
			if !n.caveat.AllowsNativeTransfer() {
				return false, OutcomeBlockedScope, "native transfer disallowed by cap " + capTag + " (scoped to '" + n.caveat.TargetRealm + "')"
			}
		}
		if !n.caveat.AllowsFunc(funcName) {
			return false, OutcomeBlockedScope, "function '" + funcName + "' not in allowlist of cap " + capTag
		}
		if amount > n.caveat.MaxPerTx {
			return false, OutcomeBlockedPerTx, "amount " + strconv.FormatInt(amount, 10) + " exceeds cap " + capTag + " maxPerTx " + strconv.FormatInt(n.caveat.MaxPerTx, 10)
		}
		if ok, deficit := n.bucket.CanConsume(amount, nowUnix); !ok {
			waitSec := n.bucket.SecondsUntilAvailable(amount, nowUnix)
			msg := "rate limit hit on cap " + capTag + " (deficit " + strconv.FormatInt(deficit, 10) + " ugnot"
			if waitSec > 0 {
				msg += ", retry in " + strconv.FormatInt(waitSec, 10) + "s)"
			} else {
				msg += ")"
			}
			return false, OutcomeBlockedRateLimit, msg
		}
		if n.spentTotal > maxInt64-amount || n.spentTotal+amount > n.caveat.TotalAllowance {
			return false, OutcomeBlockedAllowance, "amount exceeds remaining lifetime allowance on cap " + capTag + " (" + strconv.FormatInt(n.remainingAllowance(), 10) + " ugnot left)"
		}
	}

	if requireVaultBalance && amount > v.balance {
		return false, OutcomeBlockedBalance, "amount exceeds vault balance (" + strconv.FormatInt(v.balance, 10) + " ugnot)"
	}

	// Phase 2: Atomic commit across leaf and all ancestors.
	for _, n := range chainNodes {
		ok, _ := n.bucket.TryConsume(amount, nowUnix)
		if !ok {
			panic("ward: internal invariant violation during atomic bucket commit")
		}
		n.spentTotal += amount
		n.txCount++
		n.lastUsedAt = nowUnix
	}

	totalAllowedCount++
	if totalVolumeUGNOT <= maxInt64-amount {
		totalVolumeUGNOT += amount
	}
	return true, OutcomeAllowed, "ok"
}

// ExecuteTransfer executes a scoped native ugnot payout from a Ward vault in
// strict atomic mode: ANY policy violation panics and reverts the transaction.
func ExecuteTransfer(cur realm, capID uint64, to address, amount int64, memo string) {
	c := mustCap(capID)
	v := mustVault(c.vaultID)
	caller := cur.Previous().Address()
	if caller != c.grantee {
		panic("ward: caller is not capability grantee")
	}
	if !to.IsValid() {
		panic("ward: invalid recipient address")
	}
	cleanMemo := validateText(memo, maxMemoLen, true, "memo")
	nowUnix := time.Now().Unix()

	ok, outcome, reason := validateAndConsumeChain(v, c, cur.Previous().PkgPath(), false, "ExecuteTransfer", amount, true, nowUnix)
	if !ok {
		panic("ward: " + outcome + ": " + reason)
	}

	// Effects before coin transfer.
	v.balance -= amount
	detail := "to " + to.String()
	if cleanMemo != "" {
		detail += " | " + cleanMemo
	}
	recordAudit(v.id, c.id, caller, cur.Previous().PkgPath(), "ExecuteTransfer", OutcomeAllowed, amount, detail, nowUnix, runtime.ChainHeight())
	chain.Emit(
		"TransferExecuted",
		"vaultID", strconv.FormatUint(v.id, 10),
		"capID", strconv.FormatUint(c.id, 10),
		"grantee", caller.String(),
		"to", to.String(),
		"amount", strconv.FormatInt(amount, 10),
	)

	// Interaction.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
}

// TryExecuteTransfer executes a scoped native ugnot payout in forensic-telemetry
// mode: instead of panicking (which reverts GnoVM state), policy violations
// return (false, reason) cleanly while PERSISTING a BLOCKED_* AuditEvent and
// emitting ExecutionBlocked so compromised/prompt-injected agent probes are
// permanently visible on-chain in gnoweb.
func TryExecuteTransfer(cur realm, capID uint64, to address, amount int64, memo string) (bool, string) {
	c := mustCap(capID)
	v := mustVault(c.vaultID)
	caller := cur.Previous().Address()
	if !to.IsValid() {
		panic("ward: invalid recipient address")
	}
	cleanMemo := validateText(memo, maxMemoLen, true, "memo")
	nowUnix := time.Now().Unix()
	height := runtime.ChainHeight()

	if caller != c.grantee {
		totalBlockedCount++
		reason := "caller is not capability grantee"
		recordAudit(v.id, c.id, caller, cur.Previous().PkgPath(), "TryExecuteTransfer", OutcomeBlockedCaller, amount, reason, nowUnix, height)
		chain.Emit(
			"ExecutionBlocked",
			"vaultID", strconv.FormatUint(v.id, 10),
			"capID", strconv.FormatUint(c.id, 10),
			"outcome", OutcomeBlockedCaller,
			"amount", strconv.FormatInt(amount, 10),
			"reason", reason,
		)
		return false, reason
	}

	ok, outcome, reason := validateAndConsumeChain(v, c, cur.Previous().PkgPath(), false, "TryExecuteTransfer", amount, true, nowUnix)
	if !ok {
		totalBlockedCount++
		detail := reason
		if cleanMemo != "" {
			detail = reason + " | " + cleanMemo
		}
		recordAudit(v.id, c.id, caller, cur.Previous().PkgPath(), "TryExecuteTransfer", outcome, amount, detail, nowUnix, height)
		chain.Emit(
			"ExecutionBlocked",
			"vaultID", strconv.FormatUint(v.id, 10),
			"capID", strconv.FormatUint(c.id, 10),
			"outcome", outcome,
			"amount", strconv.FormatInt(amount, 10),
			"reason", reason,
		)
		return false, outcome + ": " + reason
	}

	// Effects before coin transfer.
	v.balance -= amount
	detail := "to " + to.String()
	if cleanMemo != "" {
		detail += " | " + cleanMemo
	}
	recordAudit(v.id, c.id, caller, cur.Previous().PkgPath(), "TryExecuteTransfer", OutcomeAllowed, amount, detail, nowUnix, height)
	chain.Emit(
		"TransferExecuted",
		"vaultID", strconv.FormatUint(v.id, 10),
		"capID", strconv.FormatUint(c.id, 10),
		"grantee", caller.String(),
		"to", to.String(),
		"amount", strconv.FormatInt(amount, 10),
	)

	// Interaction.
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amount)})
	return true, "ok"
}

// VerifyAndConsume is Ward's composable inter-realm firewall entrypoint.
// Any external realm calls:
//
//	ok, reason := ward.VerifyAndConsume(cross(cur), capID, "PayTask", amount)
//
// Ward cryptographically authenticates the calling realm via cur.Previous().PkgPath()
// (never a caller-supplied string) and validates transaction origin / realm grantee,
// then atomically enforces the full capability ancestor chain. Blocked attempts
// return (false, reason) cleanly while persisting forensic BLOCKED_* telemetry.
func VerifyAndConsume(cur realm, capID uint64, funcName string, amount int64) (bool, string) {
	c := mustCap(capID)
	v := mustVault(c.vaultID)
	cleanFunc := validateText(funcName, 64, false, "funcName")
	nowUnix := time.Now().Unix()
	height := runtime.ChainHeight()

	prev := cur.Previous()
	callerPkg := prev.PkgPath()
	callerAddr := prev.Address()
	txOrigin := unsafe.OriginCaller()

	// 1. Must be invoked by a code realm via cross(cur).
	if !prev.IsCode() || callerPkg == "" {
		totalBlockedCount++
		reason := "VerifyAndConsume must be called by a code realm via cross(cur)"
		recordAudit(v.id, c.id, callerAddr, callerPkg, cleanFunc, OutcomeBlockedScope, amount, reason, nowUnix, height)
		chain.Emit(
			"ExecutionBlocked",
			"vaultID", strconv.FormatUint(v.id, 10),
			"capID", strconv.FormatUint(c.id, 10),
			"outcome", OutcomeBlockedScope,
			"sourceRealm", callerPkg,
			"reason", reason,
		)
		return false, OutcomeBlockedScope + ": " + reason
	}

	// 2. Authenticate capability holder: either the EOA driving the external
	//    realm call is the grantee, or the external realm itself is the grantee.
	if txOrigin != c.grantee && callerAddr != c.grantee {
		totalBlockedCount++
		reason := "origin " + txOrigin.String() + " does not match capability grantee"
		recordAudit(v.id, c.id, txOrigin, callerPkg, cleanFunc, OutcomeBlockedCaller, amount, reason, nowUnix, height)
		chain.Emit(
			"ExecutionBlocked",
			"vaultID", strconv.FormatUint(v.id, 10),
			"capID", strconv.FormatUint(c.id, 10),
			"outcome", OutcomeBlockedCaller,
			"sourceRealm", callerPkg,
			"reason", reason,
		)
		return false, OutcomeBlockedCaller + ": " + reason
	}

	// 3. Enforce entire monotonic capability chain & consume bucket + allowance.
	ok, outcome, reason := validateAndConsumeChain(v, c, callerPkg, true, cleanFunc, amount, false, nowUnix)
	if !ok {
		totalBlockedCount++
		recordAudit(v.id, c.id, txOrigin, callerPkg, cleanFunc, outcome, amount, reason, nowUnix, height)
		chain.Emit(
			"ExecutionBlocked",
			"vaultID", strconv.FormatUint(v.id, 10),
			"capID", strconv.FormatUint(c.id, 10),
			"outcome", outcome,
			"sourceRealm", callerPkg,
			"func", cleanFunc,
			"amount", strconv.FormatInt(amount, 10),
			"reason", reason,
		)
		return false, outcome + ": " + reason
	}

	recordAudit(v.id, c.id, txOrigin, callerPkg, cleanFunc, OutcomeAllowed, amount, "approved cross-realm call "+callerPkg+"."+cleanFunc, nowUnix, height)
	chain.Emit(
		"FirewallApproved",
		"vaultID", strconv.FormatUint(v.id, 10),
		"capID", strconv.FormatUint(c.id, 10),
		"sourceRealm", callerPkg,
		"func", cleanFunc,
		"amount", strconv.FormatInt(amount, 10),
	)
	return true, "ok"
}
