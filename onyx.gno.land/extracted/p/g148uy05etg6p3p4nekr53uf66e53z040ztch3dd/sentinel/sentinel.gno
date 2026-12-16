
// Package sentinel provides a zero-dependency, deterministic Guardrail,

// Velocity-Limiter, and Circuit-Breaker engine for AI Agents and DAO vaults on Gno.land.

// Any realm can import this package in 2 lines to enforce pre-execution safety checks.

package sentinel



import (

"strconv"

"strings"

)



// VerdictCode classifies deterministic policy evaluation outcomes.

type VerdictCode string



const (

VerdictAllow              VerdictCode = "ALLOW"

VerdictBlockPaused        VerdictCode = "BLOCK_CIRCUIT_OPEN"

VerdictBlockUnauthorized  VerdictCode = "BLOCK_AGENT_UNAUTHORIZED"

VerdictBlockSingleTxLimit VerdictCode = "BLOCK_MAX_TX_EXCEEDED"

VerdictBlockVelocityLimit VerdictCode = "BLOCK_VELOCITY_EXCEEDED"

VerdictBlockTargetDenied  VerdictCode = "BLOCK_TARGET_NOT_WHITELISTED"

VerdictBlockMethodDenied  VerdictCode = "BLOCK_METHOD_FORBIDDEN"

VerdictBlockCooldown      VerdictCode = "BLOCK_COOLDOWN_ACTIVE"

VerdictBlockInvalidAmount VerdictCode = "BLOCK_INVALID_AMOUNT"

)



// Policy defines immutable safety guardrails configured by a vault owner.

type Policy struct {

MaxSingleTxUgnot   int64    // Maximum ugnot allowed in a single agent transaction

WindowLimitUgnot   int64    // Maximum cumulative ugnot allowed within WindowBlocks

WindowBlocks       int64    // Rolling block window height duration

MinCooldownBlocks  int64    // Minimum blocks required between two agent executions

MaxStrikes         int64    // Consecutive violations before Circuit Breaker trips

AllowedTargets     []string // Whitelisted target realm paths or bech32 addresses

AllowedMethods     []string // Whitelisted method names (e.g., "Transfer", "Swap")

}



// Tracker stores deterministic runtime telemetry for an agent under a Policy.

type Tracker struct {

WindowStartHeight int64

WindowSpentUgnot  int64

LastExecHeight    int64

ConsecutiveStrikes int64

TotalExecuted     int64

TotalBlocked      int64

CircuitOpen       bool

}



// Intent represents a proposed action submitted by an AI Agent (e.g., via MCP / CLI).

type Intent struct {

Agent        address

Authorized   address

Target       string

Method       string

AmountUgnot  int64

BlockHeight  int64

}



// Decision is returned by SimulatePolicy and ApplyIntent.

type Decision struct {

Allowed           bool

Code              VerdictCode

Reason            string

RemainingWindow   int64

TrippedBreaker    bool

NewStrikes        int64

}



// ValidatePolicy verifies that policy parameters are coherent and safe.

func ValidatePolicy(p Policy) (bool, string) {

if p.MaxSingleTxUgnot <= 0 {

return false, "max single tx limit must be > 0 ugnot"

}

if p.WindowLimitUgnot < p.MaxSingleTxUgnot {

return false, "window limit must be >= max single tx limit"

}

if p.WindowBlocks <= 0 {

return false, "window blocks must be > 0"

}

if p.MinCooldownBlocks < 0 {

return false, "cooldown blocks cannot be negative"

}

if p.MaxStrikes <= 0 {

return false, "max strikes must be >= 1"

}

if len(p.AllowedTargets) == 0 {

return false, "at least one allowed target must be specified"

}

return true, "valid"

}



// SimulatePolicy performs a pure Dry-Run evaluation without mutating Tracker state.

func SimulatePolicy(p Policy, tr Tracker, in Intent) Decision {

if tr.CircuitOpen {

return Decision{

Allowed:         false,

Code:            VerdictBlockPaused,

Reason:          "circuit breaker is OPEN: agent frozen until owner reset",

RemainingWindow: currentRemaining(p, tr, in.BlockHeight),

TrippedBreaker:  true,

NewStrikes:      tr.ConsecutiveStrikes,

}

}



if in.Agent != in.Authorized {

return reject(p, tr, in.BlockHeight, VerdictBlockUnauthorized,

"caller "+string(in.Agent)+" is not authorized agent "+string(in.Authorized))

}



if in.AmountUgnot < 0 {

return reject(p, tr, in.BlockHeight, VerdictBlockInvalidAmount,

"negative transfer amount is forbidden")

}



if tr.LastExecHeight > 0 && p.MinCooldownBlocks > 0 {

elapsed := in.BlockHeight - tr.LastExecHeight

if elapsed < p.MinCooldownBlocks {

wait := p.MinCooldownBlocks - elapsed

return reject(p, tr, in.BlockHeight, VerdictBlockCooldown,

"cooldown active: wait "+strconv.FormatInt(wait, 10)+" more block(s)")

}

}



if !containsExact(p.AllowedTargets, strings.TrimSpace(in.Target)) {

return reject(p, tr, in.BlockHeight, VerdictBlockTargetDenied,

"target '"+in.Target+"' is not in policy whitelist (hallucination blocked)")

}



if len(p.AllowedMethods) > 0 && !containsExact(p.AllowedMethods, strings.TrimSpace(in.Method)) {

return reject(p, tr, in.BlockHeight, VerdictBlockMethodDenied,

"method '"+in.Method+"' is forbidden by policy")

}



if in.AmountUgnot > p.MaxSingleTxUgnot {

return reject(p, tr, in.BlockHeight, VerdictBlockSingleTxLimit,

"amount "+strconv.FormatInt(in.AmountUgnot, 10)+" ugnot exceeds single-tx cap "+strconv.FormatInt(p.MaxSingleTxUgnot, 10)+" ugnot")

}



rem := currentRemaining(p, tr, in.BlockHeight)

if in.AmountUgnot > rem {

return reject(p, tr, in.BlockHeight, VerdictBlockVelocityLimit,

"amount "+strconv.FormatInt(in.AmountUgnot, 10)+" ugnot exceeds rolling window remaining "+strconv.FormatInt(rem, 10)+" ugnot")

}



return Decision{

Allowed:         true,

Code:            VerdictAllow,

Reason:          "intent satisfies all GnoSentinel guardrails",

RemainingWindow: rem - in.AmountUgnot,

TrippedBreaker:  false,

NewStrikes:      0,

}

}



// ApplyIntent evaluates an Intent AND deterministically transitions the Tracker state.

// If consecutive violations reach Policy.MaxStrikes, CircuitOpen automatically flips to true.

func ApplyIntent(p Policy, tr Tracker, in Intent) (Tracker, Decision) {

dec := SimulatePolicy(p, tr, in)

next := tr



// Roll window forward if expired

if next.WindowStartHeight == 0 || (in.BlockHeight-next.WindowStartHeight) >= p.WindowBlocks {

next.WindowStartHeight = in.BlockHeight

next.WindowSpentUgnot = 0

}



if dec.Allowed {

next.WindowSpentUgnot += in.AmountUgnot

next.LastExecHeight = in.BlockHeight

next.ConsecutiveStrikes = 0

next.TotalExecuted++

return next, dec

}



// Record violation strike unless breaker was already open

next.TotalBlocked++

if !tr.CircuitOpen {

next.ConsecutiveStrikes = dec.NewStrikes

if dec.TrippedBreaker {

next.CircuitOpen = true

}

}

return next, dec

}



func currentRemaining(p Policy, tr Tracker, height int64) int64 {

spent := tr.WindowSpentUgnot

if tr.WindowStartHeight == 0 || (height-tr.WindowStartHeight) >= p.WindowBlocks {

spent = 0

}

rem := p.WindowLimitUgnot - spent

if rem < 0 {

return 0

}

return rem

}



func reject(p Policy, tr Tracker, height int64, code VerdictCode, reason string) Decision {

strikes := tr.ConsecutiveStrikes + 1

trip := strikes >= p.MaxStrikes

if trip {

reason = reason + " [CIRCUIT BREAKER TRIPPED]"

}

return Decision{

Allowed:         false,

Code:            code,

Reason:          reason,

RemainingWindow: currentRemaining(p, tr, height),

TrippedBreaker:  trip,

NewStrikes:      strikes,

}

}



func containsExact(list []string, item string) bool {

for _, v := range list {

if v == "*" || v == item {

return true

}

}

return false

}

