package security_bounties

import (
	"chain"
	"chain/runtime"
	"errors"
	"regexp"
	"sort"
	"strings"

	"gno.land/p/moul/authz/v0"
)

func requireLive(_ int, rlm realm) error {
	if !rlm.IsCurrent() {
		return errNotLive
	}
	return nil
}

func requireModerator(_ int, rlm realm) error {
	if err := requireLive(0, rlm); err != nil {
		return err
	}
	if !moderators.Has(rlm.Previous().Address()) {
		return errors.New("unauthorized: caller is not a moderator")
	}
	return nil
}

// Validate the original spelling first: mixed-case Bech32 is invalid.
func canonicalAddress(addr address) address {
	if !addr.IsValid() {
		return ""
	}
	return address(strings.ToLower(addr.String()))
}

func moderatorAddress(addr address) address {
	addr = canonicalAddress(addr)
	if addr == "" {
		panic("invalid moderator address")
	}
	return addr
}

func ownerAddress(addr address) address {
	addr = canonicalAddress(addr)
	if addr == "" || addr == chain.PackageAddress(realmPkgPath) {
		panic("invalid owner address")
	}
	return addr
}

// realmSegments matches the VM's package segment grammar, allowing single
// hyphens or underscores only between alphanumeric runs. The authz constructor
// accepts relative paths, which hash to a different address; requireOwnerPath
// combines this grammar with the chain domain and length checks.
var realmSegments = regexp.MustCompile(`^([a-z][a-z0-9]*([-_][a-z0-9]+)*)(/[a-z][a-z0-9]*([-_][a-z0-9]+)*)*$`)

func requireOwnerPath(path string) {
	rest, ok := strings.CutPrefix(path, runtime.ChainDomain()+"/r/")
	if !ok || len(path) > 256 || path == realmPkgPath || strings.HasSuffix(path, "_test") || !realmSegments.MatchString(rest) {
		panic("invalid owner realm path")
	}
}

// A caller may also supply a prebuilt authz authority. Reject malformed
// built-ins without rewriting custom handlers or their proposer policy.
func validateAuthority(authority authz.Authority) {
	switch a := authority.(type) {
	case *authz.MemberAuthority:
		if a == nil || a.Tree().Size() == 0 {
			panic("missing owner address")
		}
		a.Tree().Iterate("", "", func(key string, _ any) bool {
			if ownerAddress(address(key)).String() != key {
				panic("noncanonical owner address")
			}
			return false
		})
	case *authz.ContractAuthority:
		// authz/v0 exposes the path only in its canonical String form.
		s, _ := strings.CutPrefix(a.String(), "contract_authority[contract=")
		path, _, _ := strings.Cut(s, ",proposer=")
		requireOwnerPath(path)
	}
}

func recipientKey(name string) string {
	return strings.ToLower(strings.TrimSpace(name))
}

func recipientAddress(name string, addr address) (address, error) {
	if addr != "" {
		addr = canonicalAddress(addr)
		if addr == "" || addr == chain.PackageAddress(realmPkgPath) {
			return "", errors.New("invalid recipient address")
		}
	}
	locked, ok := recipientAddresses.Get(recipientKey(name)).(address)
	if !ok {
		return addr, nil
	}
	if addr != "" && addr != locked {
		return "", errors.New("recipient address is locked")
	}
	return locked, nil
}

func validateBountyFields(ref, title, link, notes, recipientName string) error {
	if len(ref) > maxRefLen {
		return errors.New("advisory reference is too long")
	}
	if len(title) > maxTitleLen {
		return errors.New("title is too long")
	}
	if len(link) > maxLinkLen {
		return errors.New("link is too long")
	}
	if len(notes) > maxNotesLen {
		return errors.New("notes are too long")
	}
	if strings.TrimSpace(recipientName) == "" {
		return errors.New("recipient name cannot be empty")
	}
	if len(recipientName) > maxRecipientNameLen {
		return errors.New("recipient name is too long")
	}
	return nil
}

func validateDenom(denom string) error {
	if len(denom) < 3 || len(denom) > maxDenomLen {
		return errors.New("invalid coin denom length")
	}
	c0 := denom[0]
	if (c0 < 'a' || c0 > 'z') && c0 != '/' {
		return errors.New("invalid coin denom")
	}
	for i := 1; i < len(denom); i++ {
		c := denom[i]
		switch {
		case c >= 'a' && c <= 'z',
			c >= '0' && c <= '9',
			c == '_', c == '.', c == ':', c == '/', c == '-':
		default:
			return errors.New("invalid coin denom")
		}
	}
	return nil
}

// copyValidatedCoins validates a coin set, rejects duplicates and non-positive
// amounts, and returns a fresh copy sorted by denom.
func copyValidatedCoins(amount chain.Coins) (chain.Coins, error) {
	if len(amount) == 0 {
		return nil, errors.New("amount must contain at least one coin")
	}
	if len(amount) > maxCoinsPerAmount {
		return nil, errors.New("amount contains too many coins")
	}
	seen := make(map[string]bool, len(amount))
	out := make(chain.Coins, len(amount))
	for i, c := range amount {
		if err := validateDenom(c.Denom); err != nil {
			return nil, err
		}
		if c.Amount <= 0 {
			return nil, errors.New("coin amount must be positive")
		}
		if seen[c.Denom] {
			return nil, errors.New("duplicate coin denom: " + c.Denom)
		}
		seen[c.Denom] = true
		out[i] = chain.Coin{Denom: c.Denom, Amount: c.Amount}
	}
	sortCoins(out)
	return out, nil
}

func sortCoins(coins chain.Coins) {
	for i := 1; i < len(coins); i++ {
		j := i
		for j > 0 && coins[j].Denom < coins[j-1].Denom {
			coins[j], coins[j-1] = coins[j-1], coins[j]
			j--
		}
	}
}

func coinsEqual(a, b chain.Coins) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i].Denom != b[i].Denom || a[i].Amount != b[i].Amount {
			return false
		}
	}
	return true
}

// addToTotal accumulates a coin amount in totals, rejecting int64 overflow.
func addToTotal(totals map[string]int64, c chain.Coin) error {
	running := totals[c.Denom]
	if running > maxInt64-c.Amount {
		return errors.New("coin total overflow")
	}
	totals[c.Denom] = running + c.Amount
	return nil
}

func totalsString(totals map[string]int64) string {
	if len(totals) == 0 {
		return "none"
	}
	denoms := make([]string, 0, len(totals))
	for d := range totals {
		denoms = append(denoms, d)
	}
	sort.Strings(denoms)
	parts := make([]string, len(denoms))
	for i, d := range denoms {
		parts[i] = chain.Coin{Denom: d, Amount: totals[d]}.String()
	}
	return strings.Join(parts, ", ")
}
