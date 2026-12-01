package continuum

import (
	"chain/runtime"
	"errors"
)

var (
	ErrSessionExpired         = errors.New("continuum: session key expired")
	ErrSessionRecipientDenied = errors.New("continuum: recipient not in session allowlist")
	ErrSessionWindowExceeded  = errors.New("continuum: rolling window spend cap exceeded")
)

// SessionPolicy enforces realm-side rolling block-window spend caps and recipient allowlists
// on top of Gno v1.8 protocol session keys (runtime.GetSessionInfo()).
type SessionPolicy struct {
	Owner             address
	MaxSpendPerWindow int64
	WindowBlocks      int64
	AllowedRecipients map[address]bool
	WindowStartHeight int64
	SpentInWindow     int64
}

var sessionPolicies = make(map[address]*SessionPolicy)

// ConfigureSessionPolicy binds a rolling spend limit and optional recipient allowlist
// to a delegated session key (e.g. an autonomous gnomcp agent key).
func ConfigureSessionPolicy(cur realm, sessionKey address, maxSpendPerWindow, windowBlocks int64, allowedRecipients []address) {
	if !sessionKey.IsValid() || maxSpendPerWindow < 0 || windowBlocks <= 0 {
		panic(ErrInvalidParams)
	}
	caller := cur.Previous().Address()
	if existing, ok := sessionPolicies[sessionKey]; ok && existing.Owner != caller {
		panic(ErrUnauthorized)
	}

	allow := make(map[address]bool, len(allowedRecipients))
	for _, r := range allowedRecipients {
		if r.IsValid() {
			allow[r] = true
		}
	}

	sessionPolicies[sessionKey] = &SessionPolicy{
		Owner:             caller,
		MaxSpendPerWindow: maxSpendPerWindow,
		WindowBlocks:      windowBlocks,
		AllowedRecipients: allow,
		WindowStartHeight: runtime.ChainHeight(),
		SpentInWindow:     0,
	}
}

// enforceSessionGuard checks runtime.GetSessionInfo() on sensitive outflows.
// Master-key transactions (isSession == false) pass immediately.
func enforceSessionGuard(caller address, spendQuote int64, recipient address) {
	pubKey, _, _, isSession := runtime.GetSessionInfo()
	if !isSession {
		return
	}
	pol, ok := sessionPolicies[pubKey]
	if !ok {
		return
	}
	if pol.Owner != caller {
		panic(ErrUnauthorized)
	}
	if len(pol.AllowedRecipients) > 0 && !pol.AllowedRecipients[recipient] {
		panic(ErrSessionRecipientDenied)
	}
	if spendQuote <= 0 {
		return
	}
	nowH := runtime.ChainHeight()
	if nowH-pol.WindowStartHeight >= pol.WindowBlocks {
		pol.WindowStartHeight = nowH
		pol.SpentInWindow = 0
	}
	if pol.SpentInWindow+spendQuote > pol.MaxSpendPerWindow {
		panic(ErrSessionWindowExceeded)
	}
	pol.SpentInWindow += spendQuote
}
