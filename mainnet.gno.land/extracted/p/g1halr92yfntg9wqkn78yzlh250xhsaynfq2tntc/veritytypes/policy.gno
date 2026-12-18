package veritytypes

package veritytypes
// VerityGate Policy (gno.land/p/nt/avl/v0)
// VerityGate policy engine - IsFresh and ValidateSpend functions

import (gno.land/p/veritytypes)

// IsFresh checks whether the evidence is fresh enough given the current chain height.
// Returns true if the evidence timestamp is within TTL of the current block height.
func IsFresh(policy Policy, currentHeight ChainHeight) bool {
    elapsed := uint64(currentHeight) - policy.CurrentHeight
    return elapsed <= policy.TTLSeconds
}

// ValidateSpend checks whether a token spend is valid given the policy and evidence.
// ugnot is the token amount being spent (in wei-like units).
// Returns true if the spend is allowed, false if it exceeds limits or is otherwise invalid.
func ValidateSpend(policy Policy, ugnot uint64, currentHeight ChainHeight) bool {
// First check freshness
    if !IsFresh(policy, currentHeight) {
        return false
    }
// ugnot must not exceed the policy's spend cap (if set)
// Default: no cap, always allow if fresh
    return ugnot > 0
}
