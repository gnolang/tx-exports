package policy

import (
	"strconv"
	"strings"
)

// ValidatePolicy verifies that a Policy configuration is well-formed and safe
// before it can be stored on-chain.
func ValidatePolicy(p Policy) error {
	if p.MaxPerTx <= 0 {
		return ErrInvalidMaxPerTx
	}
	if p.InstantCap < 0 || p.InstantCap > p.MaxPerTx {
		return ErrInvalidInstantCap
	}
	if p.MaxPerWindow < p.MaxPerTx {
		return ErrInvalidMaxPerWindow
	}
	if p.WindowBlocks <= 0 {
		return ErrInvalidWindowBlocks
	}
	if p.CooldownBlocks < 0 {
		return ErrInvalidCooldownBlocks
	}
	if p.ExpiresAtHeight < 0 {
		return ErrInvalidExpiresAtHeight
	}
	for _, r := range p.AllowedRecipients {
		if strings.TrimSpace(r) == "" {
			return ErrEmptyRecipientEntry
		}
	}
	return nil
}

// EvaluateSpend evaluates a proposed ugnot spend against Policy, WindowState,
// vault state, and native GnoVM SessionContext in strict fail-closed priority order.
//
// This function is 100% pure (zero side effects) so it powers both on-chain
// enforcement in r/nym-ochyro001/ochyro and off-chain simulation in the Go CLI/MCP.
func EvaluateSpend(
	p Policy,
	w WindowState,
	vaultBalance int64,
	vaultFrozen bool,
	currentHeight int64,
	ctx SessionContext,
	recipient string,
	amount int64,
) Verdict {
	effective := EffectiveWindowSpend(p, w, currentHeight)
	remaining := p.MaxPerWindow - effective
	if remaining < 0 {
		remaining = 0
	}

	var cooldownLeft int64
	if p.CooldownBlocks > 0 && w.SpendCount > 0 && w.LastSpendHeight > 0 {
		readyHeight, ok := safeAdd(w.LastSpendHeight, p.CooldownBlocks)
		if !ok {
			cooldownLeft = maxInt64
		} else if currentHeight < readyHeight {
			cooldownLeft = readyHeight - currentHeight
		}
	}

	deny := func(code, reason string) Verdict {
		return Verdict{
			Allowed:           false,
			RequiresApproval:  false,
			Code:              code,
			Reason:            reason,
			EffectiveWindow:   effective,
			RemainingInWindow: remaining,
			CooldownRemaining: cooldownLeft,
		}
	}

	// 1. Vault-level emergency freeze overrides everything.
	if vaultFrozen {
		return deny(CodeVaultFrozen, "vault is frozen by owner emergency kill-switch")
	}

	// 2. Session key panic revocation.
	if p.Revoked {
		return deny(CodeKeyRevoked, "session key has been permanently revoked")
	}

	// 3. Native GnoVM protocol session enforcement (chain/runtime.GetSessionInfo).
	if p.RequireNativeSession && !ctx.IsNativeSession {
		return deny(CodeNativeSessionRequired, "policy requires a native GnoVM protocol session key")
	}

	// 4. Expiry checks (both block-height expiry and native session unix expiry).
	if p.ExpiresAtHeight > 0 && currentHeight >= p.ExpiresAtHeight {
		return deny(
			CodeExpired,
			"session key expired at block "+strconv.FormatInt(p.ExpiresAtHeight, 10)+
				" (current block "+strconv.FormatInt(currentHeight, 10)+")",
		)
	}
	if ctx.IsNativeSession && ctx.NativeExpiresAt > 0 && ctx.CurrentUnixTime > 0 && ctx.CurrentUnixTime >= ctx.NativeExpiresAt {
		return deny(CodeExpired, "native GnoVM session key timestamp has expired")
	}

	// 5. Positive amount guard.
	if amount <= 0 {
		return deny(CodeInvalidAmount, "spend amount must be greater than 0 ugnot")
	}

	// 6. Vault solvency guard.
	if vaultBalance < amount {
		return deny(
			CodeInsufficientBalance,
			"vault balance ("+FormatGNOT(vaultBalance)+") is lower than requested spend ("+FormatGNOT(amount)+")",
		)
	}

	// 7. Fail-closed destination allowlist check.
	trimmedRecipient := strings.TrimSpace(recipient)
	if trimmedRecipient == "" {
		return deny(CodeRecipientDenied, "recipient address is empty")
	}
	if p.RequireAllowlist && !p.HasRecipient(trimmedRecipient) {
		return deny(CodeRecipientDenied, "recipient "+trimmedRecipient+" is not on the approved allowlist")
	}

	// 8. Cooldown guard (blocks rapid-fire bot drain loops).
	if cooldownLeft > 0 {
		return deny(
			CodeCooldown,
			"cooldown active: "+strconv.FormatInt(cooldownLeft, 10)+" block(s) remaining before next spend",
		)
	}

	// 9. Hard per-transaction ceiling.
	if amount > p.MaxPerTx {
		return deny(
			CodeTxCapExceeded,
			"requested "+FormatGNOT(amount)+" exceeds per-transaction cap of "+FormatGNOT(p.MaxPerTx),
		)
	}

	// 10. Two-bucket sliding-window ceiling (overflow-safe).
	projected, ok := safeAdd(effective, amount)
	if !ok || projected > p.MaxPerWindow {
		return deny(
			CodeWindowCapExceeded,
			"requested "+FormatGNOT(amount)+" exceeds remaining sliding-window budget of "+FormatGNOT(remaining)+
				" (window cap "+FormatGNOT(p.MaxPerWindow)+")",
		)
	}

	// 11. 2-Tier Owner Co-Sign Threshold (InstantCap < amount <= MaxPerTx).
	if p.InstantCap > 0 && amount > p.InstantCap {
		return Verdict{
			Allowed:           true,
			RequiresApproval:  true,
			Code:              CodeNeedsApproval,
			Reason:            "amount " + FormatGNOT(amount) + " exceeds instant cap " + FormatGNOT(p.InstantCap) + "; queued for owner co-sign",
			EffectiveWindow:   effective,
			RemainingInWindow: p.MaxPerWindow - projected,
			CooldownRemaining: 0,
		}
	}

	// 12. All guardrails passed — instant execution authorized.
	return Verdict{
		Allowed:           true,
		RequiresApproval:  false,
		Code:              CodeOK,
		Reason:            "authorized within all Ochyro guardrails",
		EffectiveWindow:   effective,
		RemainingInWindow: p.MaxPerWindow - projected,
		CooldownRemaining: 0,
	}
}

// ParseRecipientsCSV parses a comma-separated list of recipient addresses,
// trimming whitespace and deduplicating entries.
func ParseRecipientsCSV(csv string) []string {
	if strings.TrimSpace(csv) == "" {
		return nil
	}
	parts := strings.Split(csv, ",")
	out := make([]string, 0, len(parts))
	for _, raw := range parts {
		item := strings.TrimSpace(raw)
		if item == "" {
			continue
		}
		dup := false
		for _, existing := range out {
			if existing == item {
				dup = true
				break
			}
		}
		if !dup {
			out = append(out, item)
		}
	}
	return out
}

// FormatGNOT formats an integer ugnot amount into human-readable GNOT + ugnot
// (e.g., 500000 -> "0.500000 GNOT (500000ugnot)").
func FormatGNOT(ugnot int64) string {
	neg := ""
	v := ugnot
	if v < 0 {
		neg = "-"
		if v == -maxInt64-1 {
			return strconv.FormatInt(ugnot, 10) + "ugnot"
		}
		v = -v
	}
	whole := v / 1000000
	frac := v % 1000000
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	return neg + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT (" + strconv.FormatInt(ugnot, 10) + "ugnot)"
}
