package leash

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nym-leash001/allowance"
)

const maxRecipients = 10

var (
	allowances avl.Tree // allowKey(agent, tokenKey) -> *Allowance
	agentOwner avl.Tree // agent address -> owner address (D-008)
)

type Allowance struct {
	Owner      address
	Agent      address
	TokenKey   string // "ugnot" or a GRC20 registry key
	PerPeriod  int64  // base units
	PeriodSec  int64
	PerTxCap   int64     // 0 = none
	ExpiresAt  int64     // unix seconds, 0 = none
	Recipients []address // empty = any
	Window     allowance.Window
}

// SetAllowance creates or replaces the caller's allowance for agent; a replacement keeps the current window and its spent amount.
func SetAllowance(cur realm, agent address, tokenKey string, perPeriod, periodSec, perTxCap, expiresAt int64, recipients []address) {
	validToken(tokenKey)
	mustPositive(perPeriod)
	if periodSec <= 0 {
		panic(ErrInvalidPeriod)
	}
	if perTxCap < 0 {
		panic(ErrInvalidAmount)
	}
	now := time.Now().Unix()
	if expiresAt != 0 && expiresAt <= now {
		panic(ErrExpired)
	}
	owner := cur.Previous().Address()
	if agent == owner {
		panic(ErrAgentTaken)
	}
	if len(recipients) > maxRecipients {
		panic(ErrTooManyRecipients)
	}
	if o, ok := ownerOf(agent); ok && o != owner {
		panic(ErrAgentTaken)
	}

	window := allowance.New(now)
	if old := allowances.Get(allowKey(agent, tokenKey)); old != nil {
		window = old.(*Allowance).Window
	}
	agentOwner.Set(agent.String(), owner)
	allowances.Set(allowKey(agent, tokenKey), &Allowance{
		Owner:      owner,
		Agent:      agent,
		TokenKey:   tokenKey,
		PerPeriod:  perPeriod,
		PeriodSec:  periodSec,
		PerTxCap:   perTxCap,
		ExpiresAt:  expiresAt,
		Recipients: append([]address(nil), recipients...),
		Window:     window,
	})
	chain.Emit("AllowanceSet",
		"owner", owner.String(),
		"agent", agent.String(),
		"token", tokenKey,
		"perPeriod", strconv.FormatInt(perPeriod, 10),
		"periodSec", strconv.FormatInt(periodSec, 10),
		"perTxCap", strconv.FormatInt(perTxCap, 10),
		"expiresAt", strconv.FormatInt(expiresAt, 10),
	)
}

// Revoke deletes one allowance; the agent stays owned by the caller.
func Revoke(cur realm, agent address, tokenKey string) {
	owner := cur.Previous().Address()
	mustOwn(agent, owner)
	if _, removed := allowances.Remove(allowKey(agent, tokenKey)); !removed {
		panic(ErrNoAllowance)
	}
	emitRevoked(owner, agent, tokenKey)
}

// RevokeAll deletes every allowance of agent and frees it for any owner.
func RevokeAll(cur realm, agent address) {
	owner := cur.Previous().Address()
	mustOwn(agent, owner)
	allowances.Remove(allowKey(agent, ugnot))
	tokens.Iterate("", "", func(tokenKey string, _ any) bool {
		allowances.Remove(allowKey(agent, tokenKey))
		return false
	})
	agentOwner.Remove(agent.String())
	emitRevoked(owner, agent, "*")
}

func mustOwn(agent, owner address) {
	if o, ok := ownerOf(agent); !ok || o != owner {
		panic(ErrNotOwner)
	}
}

func emitRevoked(owner, agent address, tokenKey string) {
	chain.Emit("Revoked", "owner", owner.String(), "agent", agent.String(), "token", tokenKey)
}

func ownerOf(agent address) (address, bool) {
	if v := agentOwner.Get(agent.String()); v != nil {
		return v.(address), true
	}
	return "", false
}
