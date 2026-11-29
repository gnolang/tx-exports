// Package ocap provides pure, deterministic Object-Capability (OCap) caveat
// definitions, strict monotonic sub-delegation attenuation verification, and
// overflow-safe integer token-bucket rate limiters.
//
// Zero mutable package state; safe for import by any stateful realm.
package ocap

import (
	"errors"
	"sort"
	"strings"
)

const (
	// Wildcard represents an unrestricted realm or function scope.
	Wildcard = "*"

	// MaxDelegationDepth caps the maximum sub-delegation chain depth to keep
	// ancestor verification and DFS revocation strictly bounded in gas.
	MaxDelegationDepth = 8

	// MaxTargetRealmLen bounds TargetRealm string length.
	MaxTargetRealmLen = 128

	// MaxAllowedFuncsCount bounds the number of function names in an allowlist.
	MaxAllowedFuncsCount = 32

	// MaxFuncNameLen bounds any single function identifier in an allowlist.
	MaxFuncNameLen = 64
)

// Caveat defines the complete, immutable security envelope attached to an
// object-capability node. Every field is monotonically attenuated when a
// capability is sub-delegated from parent to child.
type Caveat struct {
	// MaxPerTx is the maximum ugnot spend permitted in a single execution.
	MaxPerTx int64

	// BucketCapacity is the maximum burst allowance (ugnot) held by the
	// deterministic token bucket. Must be >= MaxPerTx.
	BucketCapacity int64

	// RefillPerSec is the ugnot replenished per second of block time.
	// Zero denotes a static (non-refilling) burst budget.
	RefillPerSec int64

	// TotalAllowance is the cumulative lifetime ugnot ceiling across all
	// executions under this capability. Must be >= BucketCapacity.
	TotalAllowance int64

	// TargetRealm restricts which realm can consume this capability:
	//   - ""               : native Ward vault transfers only
	//   - "*"              : native vault transfers OR any external realm
	//   - "gno.land/r/..." : strictly that exact external realm pkgPath
	TargetRealm string

	// AllowedFuncs is a canonical, sorted, deduplicated comma-separated list
	// of permitted function names, or "*" for any function. Empty is invalid
	// (fail-closed).
	AllowedFuncs string

	// ExpiresAtUnix is the Unix timestamp (seconds) after which the capability
	// cannot execute or sub-delegate. Zero denotes no expiry.
	ExpiresAtUnix int64

	// MaxDepth is the remaining number of sub-delegation hops permitted beneath
	// this capability. Zero denotes a leaf capability that cannot sub-delegate.
	MaxDepth int
}

// NormalizeFuncsCSV parses, trims, validates, deduplicates, and sorts a
// comma-separated list of function names (or "*").
func NormalizeFuncsCSV(raw string) (string, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", errors.New("ocap: allowedFuncs cannot be empty (use '*' or comma-separated names)")
	}
	if trimmed == Wildcard {
		return Wildcard, nil
	}

	parts := strings.Split(trimmed, ",")
	seen := make([]string, 0, len(parts))
	for _, p := range parts {
		name := strings.TrimSpace(p)
		if name == "" {
			continue
		}
		if name == Wildcard {
			return "", errors.New("ocap: wildcard '*' cannot be mixed with explicit function names")
		}
		if !isValidIdent(name) {
			return "", errors.New("ocap: invalid function name in allowedFuncs")
		}
		dup := false
		for _, s := range seen {
			if s == name {
				dup = true
				break
			}
		}
		if !dup {
			seen = append(seen, name)
		}
	}

	if len(seen) == 0 {
		return "", errors.New("ocap: allowedFuncs must contain at least one function name")
	}
	if len(seen) > MaxAllowedFuncsCount {
		return "", errors.New("ocap: too many entries in allowedFuncs")
	}

	sort.Strings(seen)
	return strings.Join(seen, ","), nil
}

// Validate checks internal structural consistency of a single Caveat.
func (c Caveat) Validate() error {
	if c.MaxPerTx <= 0 {
		return errors.New("ocap: maxPerTx must be > 0")
	}
	if c.BucketCapacity <= 0 {
		return errors.New("ocap: bucketCapacity must be > 0")
	}
	if c.MaxPerTx > c.BucketCapacity {
		return errors.New("ocap: maxPerTx cannot exceed bucketCapacity")
	}
	if c.RefillPerSec < 0 {
		return errors.New("ocap: refillPerSec cannot be negative")
	}
	if c.TotalAllowance <= 0 {
		return errors.New("ocap: totalAllowance must be > 0")
	}
	if c.BucketCapacity > c.TotalAllowance {
		return errors.New("ocap: bucketCapacity cannot exceed totalAllowance")
	}
	if c.ExpiresAtUnix < 0 {
		return errors.New("ocap: expiresAtUnix cannot be negative")
	}
	if c.MaxDepth < 0 || c.MaxDepth > MaxDelegationDepth {
		return errors.New("ocap: maxDepth out of range [0..8]")
	}
	if err := validateTargetRealm(c.TargetRealm); err != nil {
		return err
	}
	canonical, err := NormalizeFuncsCSV(c.AllowedFuncs)
	if err != nil {
		return err
	}
	if canonical != c.AllowedFuncs {
		return errors.New("ocap: allowedFuncs must be normalized via NormalizeFuncsCSV")
	}
	return nil
}

// CheckAttenuation proves mathematically that child is a strictly non-escalating
// (monotonic) attenuation of parent across EVERY caveat dimension.
// Returns nil iff child <= parent on all bounds, scope, expiry, and depth.
func CheckAttenuation(parent, child Caveat) error {
	if err := parent.Validate(); err != nil {
		return errors.New("ocap: invalid parent caveat: " + err.Error())
	}
	if err := child.Validate(); err != nil {
		return errors.New("ocap: invalid child caveat: " + err.Error())
	}

	// 1. Sub-delegation depth must strictly decrease.
	if parent.MaxDepth <= 0 {
		return errors.New("ocap: parent is a leaf capability (maxDepth == 0) and cannot sub-delegate")
	}
	if child.MaxDepth >= parent.MaxDepth {
		return errors.New("ocap: child maxDepth must be strictly less than parent maxDepth")
	}

	// 2. Monetary & rate-limit ceilings must be monotonically non-increasing.
	if child.MaxPerTx > parent.MaxPerTx {
		return errors.New("ocap: escalation blocked: child maxPerTx exceeds parent")
	}
	if child.BucketCapacity > parent.BucketCapacity {
		return errors.New("ocap: escalation blocked: child bucketCapacity exceeds parent")
	}
	if child.RefillPerSec > parent.RefillPerSec {
		return errors.New("ocap: escalation blocked: child refillPerSec exceeds parent")
	}
	if child.TotalAllowance > parent.TotalAllowance {
		return errors.New("ocap: escalation blocked: child totalAllowance exceeds parent")
	}

	// 3. TargetRealm can only narrow: "*" -> anything valid; specific/"" -> identical only.
	if parent.TargetRealm != Wildcard && child.TargetRealm != parent.TargetRealm {
		return errors.New("ocap: escalation blocked: child targetRealm widens or diverges from parent")
	}

	// 4. AllowedFuncs must be a subset of parent.AllowedFuncs.
	if !isSubsetFuncs(parent.AllowedFuncs, child.AllowedFuncs) {
		return errors.New("ocap: escalation blocked: child allowedFuncs is not a subset of parent")
	}

	// 5. Expiry can only tighten (earlier or equal). Finite parent cannot spawn indefinite child.
	if parent.ExpiresAtUnix > 0 {
		if child.ExpiresAtUnix == 0 || child.ExpiresAtUnix > parent.ExpiresAtUnix {
			return errors.New("ocap: escalation blocked: child expiry exceeds parent expiry")
		}
	}

	return nil
}

// IsExpired returns true if the caveat has a finite expiry that has elapsed
// at or before nowUnix.
func (c Caveat) IsExpired(nowUnix int64) bool {
	return c.ExpiresAtUnix > 0 && nowUnix >= c.ExpiresAtUnix
}

// AllowsNativeTransfer returns true if this caveat permits native vault transfers.
func (c Caveat) AllowsNativeTransfer() bool {
	return c.TargetRealm == "" || c.TargetRealm == Wildcard
}

// AllowsExternalRealm returns true if this caveat permits cross-realm calls
// originating from callerPkgPath.
func (c Caveat) AllowsExternalRealm(callerPkgPath string) bool {
	if callerPkgPath == "" {
		return false
	}
	if c.TargetRealm == Wildcard {
		return true
	}
	return c.TargetRealm != "" && c.TargetRealm == callerPkgPath
}

// AllowsFunc returns true if funcName is allowed under AllowedFuncs.
func (c Caveat) AllowsFunc(funcName string) bool {
	if funcName == "" {
		return false
	}
	if c.AllowedFuncs == Wildcard {
		return true
	}
	for _, entry := range strings.Split(c.AllowedFuncs, ",") {
		if entry == funcName {
			return true
		}
	}
	return false
}

func isSubsetFuncs(parentCSV, childCSV string) bool {
	if parentCSV == Wildcard {
		return true
	}
	if childCSV == Wildcard {
		return false
	}
	parentEntries := strings.Split(parentCSV, ",")
	childEntries := strings.Split(childCSV, ",")
	for _, ch := range childEntries {
		found := false
		for _, pa := range parentEntries {
			if pa == ch {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

func validateTargetRealm(target string) error {
	if target == "" || target == Wildcard {
		return nil
	}
	if len(target) > MaxTargetRealmLen {
		return errors.New("ocap: targetRealm exceeds max length")
	}
	if !strings.HasPrefix(target, "gno.land/r/") {
		return errors.New("ocap: targetRealm must be '', '*', or start with 'gno.land/r/'")
	}
	if strings.ContainsAny(target, " \t\r\n<>\"'\\") {
		return errors.New("ocap: targetRealm contains forbidden characters")
	}
	return nil
}

func isValidIdent(s string) bool {
	if len(s) == 0 || len(s) > MaxFuncNameLen {
		return false
	}
	for i := 0; i < len(s); i++ {
		ch := s[i]
		isLetter := (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_'
		isDigit := ch >= '0' && ch <= '9'
		if i == 0 && !isLetter {
			return false
		}
		if !isLetter && !isDigit {
			return false
		}
	}
	return true
}
