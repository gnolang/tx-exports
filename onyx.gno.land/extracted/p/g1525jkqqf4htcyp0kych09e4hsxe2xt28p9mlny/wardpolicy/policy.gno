// Package wardpolicy provides pure, stateless policy validation, deterministic
// block-epoch budget accounting, target-realm allowlist matching, and SHA-256
// receipt digest validation for AI agents operating on Gno.land.
//
// All types in this package are plain value structs with no hidden callbacks or
// mutable global state, making wardpolicy safe to import from any realm.
package wardpolicy

import (
	"errors"
	"strconv"
	"strings"
)

const (
	MaxLabelLen             = 64
	MaxModelLen             = 64
	MaxActionKindLen        = 32
	MaxTargetLen            = 128
	MaxSummaryLen           = 280
	MaxReasonLen            = 280
	MaxAllowedTargetsLen    = 512
	MaxAllowedTargetEntries = 16
	DigestHexLen            = 64
	UgnotPerGnot            = int64(1000000)
)

// Policy defines deterministic spending and target-scope guardrails for an AI agent.
type Policy struct {
	MaxPerAction   int64  // Maximum ugnot allowed per single action (0 = record-only, no spending)
	MaxPerEpoch    int64  // Maximum cumulative ugnot allowed within one EpochBlocks window
	EpochBlocks    int64  // Length of each budget window in blocks (>= 1)
	AllowedTargets string // "*" or comma-separated allowed realm/action target prefixes
}

// BudgetSnapshot captures an agent's rolling epoch spending state.
type BudgetSnapshot struct {
	EpochStartHeight int64
	EpochSpent       int64
}

// ValidatePolicy verifies that a Policy is well-formed and internally consistent.
func ValidatePolicy(p Policy) error {
	if p.MaxPerAction < 0 {
		return errors.New("maxPerAction must be non-negative")
	}
	if p.MaxPerEpoch < 0 {
		return errors.New("maxPerEpoch must be non-negative")
	}
	if p.EpochBlocks < 1 {
		return errors.New("epochBlocks must be at least 1")
	}
	if p.MaxPerAction > p.MaxPerEpoch {
		return errors.New("maxPerAction cannot exceed maxPerEpoch")
	}
	if _, err := ParseAllowedTargets(p.AllowedTargets); err != nil {
		return err
	}
	return nil
}

// ParseAllowedTargets splits and validates an allowlist CSV string.
// "*" matches any non-empty target. Otherwise, each entry is treated as a
// required target prefix (for example "gno.land/r/demo/").
func ParseAllowedTargets(csv string) ([]string, error) {
	trimmed := strings.TrimSpace(csv)
	if trimmed == "" {
		return nil, errors.New("allowedTargets cannot be empty (use '*' for wildcard)")
	}
	if len(trimmed) > MaxAllowedTargetsLen {
		return nil, errors.New("allowedTargets exceeds maximum length")
	}
	parts := strings.Split(trimmed, ",")
	if len(parts) > MaxAllowedTargetEntries {
		return nil, errors.New("allowedTargets has too many entries")
	}
	out := make([]string, 0, len(parts))
	for _, raw := range parts {
		entry := strings.TrimSpace(raw)
		if entry == "" {
			return nil, errors.New("allowedTargets contains an empty entry")
		}
		if len(entry) > MaxTargetLen {
			return nil, errors.New("allowedTargets entry exceeds maximum target length")
		}
		if strings.ContainsAny(entry, "\r\n\t ") {
			return nil, errors.New("allowedTargets entry cannot contain whitespace")
		}
		out = append(out, entry)
	}
	return out, nil
}

// ValidateTarget checks that an action target identifier is non-empty and bounded.
func ValidateTarget(target string) error {
	t := strings.TrimSpace(target)
	if t == "" {
		return errors.New("target cannot be empty")
	}
	if len(t) > MaxTargetLen {
		return errors.New("target exceeds maximum length")
	}
	if t != target || strings.ContainsAny(t, "\r\n\t ") {
		return errors.New("target cannot contain whitespace")
	}
	return nil
}

// TargetAllowed returns true when target satisfies allowedCSV.
func TargetAllowed(allowedCSV, target string) bool {
	if ValidateTarget(target) != nil {
		return false
	}
	entries, err := ParseAllowedTargets(allowedCSV)
	if err != nil {
		return false
	}
	for _, entry := range entries {
		if entry == "*" {
			return true
		}
		if target == entry || strings.HasPrefix(target, entry) {
			return true
		}
	}
	return false
}

// ValidateDigest enforces a canonical 64-character lowercase hexadecimal SHA-256 digest.
func ValidateDigest(hexStr string) error {
	if len(hexStr) != DigestHexLen {
		return errors.New("digest must be 64 lowercase hex characters (SHA-256)")
	}
	for i := 0; i < len(hexStr); i++ {
		c := hexStr[i]
		isDigit := c >= '0' && c <= '9'
		isLowerHex := c >= 'a' && c <= 'f'
		if !isDigit && !isLowerHex {
			return errors.New("digest must contain only lowercase hex characters 0-9a-f")
		}
	}
	return nil
}

// RollEpoch advances the budget window when currentHeight has reached or passed
// snap.EpochStartHeight + p.EpochBlocks.
func RollEpoch(p Policy, snap BudgetSnapshot, currentHeight int64) BudgetSnapshot {
	if p.EpochBlocks < 1 {
		return snap
	}
	if snap.EpochStartHeight <= 0 {
		return BudgetSnapshot{
			EpochStartHeight: currentHeight,
			EpochSpent:       0,
		}
	}
	if currentHeight >= snap.EpochStartHeight && currentHeight-snap.EpochStartHeight >= p.EpochBlocks {
		return BudgetSnapshot{
			EpochStartHeight: currentHeight,
			EpochSpent:       0,
		}
	}
	return snap
}

// RemainingEpochBudget returns how many ugnot remain available in the active epoch.
func RemainingEpochBudget(p Policy, snap BudgetSnapshot, currentHeight int64) int64 {
	rolled := RollEpoch(p, snap, currentHeight)
	if rolled.EpochSpent >= p.MaxPerEpoch {
		return 0
	}
	return p.MaxPerEpoch - rolled.EpochSpent
}

// EvaluateSpend checks target allowlist, per-action spend limit, and rolling
// epoch budget, returning the updated BudgetSnapshot on success.
func EvaluateSpend(p Policy, snap BudgetSnapshot, currentHeight int64, spend int64, target string) (BudgetSnapshot, error) {
	if err := ValidatePolicy(p); err != nil {
		return snap, err
	}
	if spend < 0 {
		return snap, errors.New("spend amount cannot be negative")
	}
	if !TargetAllowed(p.AllowedTargets, target) {
		return snap, errors.New("target is not permitted by agent policy")
	}
	rolled := RollEpoch(p, snap, currentHeight)
	if spend == 0 {
		return rolled, nil
	}
	if spend > p.MaxPerAction {
		return snap, errors.New("spend exceeds maxPerAction policy cap")
	}
	if rolled.EpochSpent > p.MaxPerEpoch || spend > p.MaxPerEpoch-rolled.EpochSpent {
		return snap, errors.New("spend exceeds remaining epoch budget")
	}
	rolled.EpochSpent += spend
	return rolled, nil
}

// FormatGNOT formats an integer ugnot amount as a deterministic GNOT string
// without floating-point arithmetic (for example 1500000 -> "1.500000 GNOT").
func FormatGNOT(ugnot int64) string {
	neg := false
	v := ugnot
	if v < 0 {
		neg = true
		v = -v
	}
	whole := v / UgnotPerGnot
	frac := v % UgnotPerGnot
	fracStr := strconv.FormatInt(frac, 10)
	for len(fracStr) < 6 {
		fracStr = "0" + fracStr
	}
	prefix := ""
	if neg {
		prefix = "-"
	}
	return prefix + strconv.FormatInt(whole, 10) + "." + fracStr + " GNOT"
}

// ShortHash abbreviates a 64-char digest for compact tables while keeping both ends visible.
func ShortHash(digest string) string {
	if len(digest) <= 16 {
		return digest
	}
	return digest[:10] + "..." + digest[len(digest)-6:]
}

// ShortAddr abbreviates a bech32 address for compact tables.
func ShortAddr(addr string) string {
	if len(addr) <= 18 {
		return addr
	}
	return addr[:10] + "..." + addr[len(addr)-6:]
}
