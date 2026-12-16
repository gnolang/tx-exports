package continuum

import (
	"chain/runtime"
	"errors"
	"time"
)

var (
	ErrSessionExpired         = errors.New("continuum: session key expired")
	ErrSessionRecipientDenied = errors.New("continuum: recipient not in session allowlist")
	ErrSessionWindowExceeded  = errors.New("continuum: rolling window spend cap exceeded")
	ErrSessionSelfEscalation  = errors.New("continuum: session key cannot modify session policy")
)

type SessionPolicy struct {
	Owner             address
	MaxSpendPerWindow int64
	WindowBlocks      int64
	AllowedRecipients map[address]bool
	WindowStartHeight int64
	SpentInWindow     int64
}

var sessionPolicies = make(map[string]*SessionPolicy)

func sessionPolicyKey(owner, sessionKey address) string {
	return owner.String() + "|" + sessionKey.String()
}

func ConfigureSessionPolicy(cur realm, sessionKey address, maxSpendPerWindow, windowBlocks int64, allowedRecipients []address) {
	if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
		panic(ErrSessionSelfEscalation)
	}
	caller := mustCaller(0, cur)
	if !sessionKey.IsValid() || maxSpendPerWindow < 0 || windowBlocks <= 0 {
		panic(ErrInvalidParams)
	}

	allow := make(map[address]bool, len(allowedRecipients))
	for _, r := range allowedRecipients {
		if r.IsValid() {
			allow[r] = true
		}
	}

	sessionPolicies[sessionPolicyKey(caller, sessionKey)] = &SessionPolicy{
		Owner:             caller,
		MaxSpendPerWindow: maxSpendPerWindow,
		WindowBlocks:      windowBlocks,
		AllowedRecipients: allow,
		WindowStartHeight: runtime.ChainHeight(),
		SpentInWindow:     0,
	}
}

func RevokeSessionPolicy(cur realm, sessionKey address) {
	if _, _, _, isSession := runtime.GetSessionInfo(); isSession {
		panic(ErrSessionSelfEscalation)
	}
	caller := mustCaller(0, cur)
	if !sessionKey.IsValid() {
		panic(ErrInvalidParams)
	}
	delete(sessionPolicies, sessionPolicyKey(caller, sessionKey))
}

func GetSessionPolicySnapshot(owner, sessionKey address) (maxSpend, windowBlocks, spent int64, exists bool) {
	pol, ok := sessionPolicies[sessionPolicyKey(owner, sessionKey)]
	if !ok || pol == nil {
		return 0, 0, 0, false
	}
	return pol.MaxSpendPerWindow, pol.WindowBlocks, pol.SpentInWindow, true
}

func enforceSessionGuard(caller address, spendUnits int64, recipient address) {
	pubKey, expiresAt, _, isSession := runtime.GetSessionInfo()
	if !isSession {
		return
	}

	if expiresAt >= 1_000_000_000 {
		if time.Now().Unix() >= expiresAt {
			panic(ErrSessionExpired)
		}
	} else if expiresAt > 0 && runtime.ChainHeight() > expiresAt {
		panic(ErrSessionExpired)
	}

	pol, ok := sessionPolicies[sessionPolicyKey(caller, pubKey)]
	if !ok {
		return
	}
	if pol.Owner != caller {
		panic(ErrUnauthorized)
	}
	if recipient != "" && len(pol.AllowedRecipients) > 0 && !pol.AllowedRecipients[recipient] {
		panic(ErrSessionRecipientDenied)
	}
	if spendUnits < 0 {
		panic(ErrInvalidAmount)
	}
	if spendUnits == 0 {
		return
	}
	nowH := runtime.ChainHeight()
	if nowH-pol.WindowStartHeight >= pol.WindowBlocks {
		pol.WindowStartHeight = nowH
		pol.SpentInWindow = 0
	}
	if spendUnits > pol.MaxSpendPerWindow || pol.SpentInWindow > pol.MaxSpendPerWindow-spendUnits {
		panic(ErrSessionWindowExceeded)
	}
	pol.SpentInWindow += spendUnits
}
