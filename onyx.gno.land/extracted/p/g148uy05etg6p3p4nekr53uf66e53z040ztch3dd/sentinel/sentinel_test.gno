
package sentinel



import "testing"



const (

agentAddr = address("g1agent000000000000000000000000000000001")

rogueAddr = address("g1rogue000000000000000000000000000000009")

)



func samplePolicy() Policy {

return Policy{

MaxSingleTxUgnot:  500_000,   // 0.5 GNOT

WindowLimitUgnot:  1_000_000, // 1.0 GNOT per 100 blocks

WindowBlocks:      100,

MinCooldownBlocks: 2,

MaxStrikes:        2,

AllowedTargets:    []string{"gno.land/r/gnoswap/pool", "g1treasury0000000000000000000000000001"},

AllowedMethods:    []string{"Swap", "Transfer"},

}

}



func TestValidatePolicy(t *testing.T) {

ok, _ := ValidatePolicy(samplePolicy())

if !ok {

t.Fatalf("expected valid sample policy")

}

bad := samplePolicy()

bad.WindowLimitUgnot = 100

ok2, _ := ValidatePolicy(bad)

if ok2 {

t.Fatalf("expected invalid policy when window < single tx")

}

}



func TestLifecycleVelocityAndCircuitBreaker(t *testing.T) {

p := samplePolicy()

tr := Tracker{}



// 1. Valid execution

tr, dec := ApplyIntent(p, tr, Intent{

Agent:       agentAddr,

Authorized:  agentAddr,

Target:      "gno.land/r/gnoswap/pool",

Method:      "Swap",

AmountUgnot: 400_000,

BlockHeight: 10,

})

if !dec.Allowed || dec.Code != VerdictAllow {

t.Fatalf("expected allow, got %s: %s", dec.Code, dec.Reason)

}

if dec.RemainingWindow != 600_000 {

t.Fatalf("expected 600000 remaining, got %d", dec.RemainingWindow)

}



// 2. Cooldown violation at block 11 (Strike 1 of 2)

tr, dec = ApplyIntent(p, tr, Intent{

Agent:       agentAddr,

Authorized:  agentAddr,

Target:      "gno.land/r/gnoswap/pool",

Method:      "Swap",

AmountUgnot: 100_000,

BlockHeight: 11,

})

if dec.Allowed || dec.Code != VerdictBlockCooldown || tr.CircuitOpen {

t.Fatalf("expected cooldown strike 1 without trip, got %v / open=%v", dec.Code, tr.CircuitOpen)

}



// 3. Hallucinated target at block 15 (Strike 2 of 2 -> TRIPS CIRCUIT BREAKER)

tr, dec = ApplyIntent(p, tr, Intent{

Agent:       agentAddr,

Authorized:  agentAddr,

Target:      "gno.land/r/malicious/drainer",

Method:      "Swap",

AmountUgnot: 100_000,

BlockHeight: 15,

})

if dec.Allowed || dec.Code != VerdictBlockTargetDenied || !tr.CircuitOpen || !dec.TrippedBreaker {

t.Fatalf("expected circuit breaker trip on strike 2, got code=%s open=%v", dec.Code, tr.CircuitOpen)

}



// 4. Subsequent valid intent MUST still be blocked while CircuitOpen == true

tr, dec = ApplyIntent(p, tr, Intent{

Agent:       agentAddr,

Authorized:  agentAddr,

Target:      "gno.land/r/gnoswap/pool",

Method:      "Swap",

AmountUgnot: 50_000,

BlockHeight: 30,

})

if dec.Allowed || dec.Code != VerdictBlockPaused {

t.Fatalf("expected BLOCK_CIRCUIT_OPEN, got %s", dec.Code)

}



// 5. Rolling window reset check after manual breaker reset

tr.CircuitOpen = false

tr.ConsecutiveStrikes = 0

sim := SimulatePolicy(p, tr, Intent{

Agent:       agentAddr,

Authorized:  agentAddr,

Target:      "gno.land/r/gnoswap/pool",

Method:      "Swap",

AmountUgnot: 500_000,

BlockHeight: 120, // > 10 + 100 window

})

if !sim.Allowed || sim.RemainingWindow != 500_000 {

t.Fatalf("expected rolling window reset at block 120, got allowed=%v rem=%d", sim.Allowed, sim.RemainingWindow)

}



// 6. Unauthorized caller check

simRogue := SimulatePolicy(p, tr, Intent{

Agent:       rogueAddr,

Authorized:  agentAddr,

Target:      "gno.land/r/gnoswap/pool",

Method:      "Swap",

AmountUgnot: 10_000,

BlockHeight: 130,

})

if simRogue.Allowed || simRogue.Code != VerdictBlockUnauthorized {

t.Fatalf("expected unauthorized block")

}

}

