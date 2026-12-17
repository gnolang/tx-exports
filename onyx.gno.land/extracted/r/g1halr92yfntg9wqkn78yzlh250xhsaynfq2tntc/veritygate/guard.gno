package veritygate

package veritygate
// VerityGate Verdict Guard (gno.land/r/nt/avl/v0)
// VerityGate cross-realm enforcement & guarded send
// Uses cur realm on exported state-mutating functions; never shadow builtins

import (
    gno.land/p/nt/avl/v0 as avl
    gno.land/r/veritytypes as types
    gno.land/w/cur
)

// Global guard state - references the registry by deployer address
var (
    guardRegistry types.address
    guardState    struct {
        recordedHeights map[types.address]uint64
    }
)

// Initialize the guard with a registry address
func InitGuard(registryAddress types.address) {
    guardRegistry = registryAddress
    guardState.recordedHeights = make(map[types.address]uint64)
}

// Check whether a subject meets the freshness policy
// subject - the token address to check
// maxAge - maximum publication age in seconds, inclusive; zero always denies
// returns (allowed, reason) - allowed boolean and Reason code
func CheckSubject(subject types.address, maxAge uint64) (bool, uint8) {
    cur realm {
        var latest types.Record
        var hasRecord bool
        
// Get the latest record from the registry
// In a real implementation, this would query the registry
// For now, check if we have a recorded height
        h, exists := guardState.recordedHeights[subject]
        hasRecord = exists
        
        if !hasRecord {
            return false, 0  # NO_RECORD
        }
        
// Check for HIGH verdict - not shown in this simplified version
// Check for HONEYPOT verdict - not shown in this simplified version
        
// Age check: if maxAge == 0, always deny
        if maxAge == 0 {
            return false, 5  # EXPIRED
        }
        
// Check if the record timestamp is in the future
// forge-lint: disable-next-line(block-timestamp)
        if latest.Timestamp > cur block.timestamp {
            return false, 6  # FUTURE_TIMESTAMP
        }
        
// Check publication age
// forge-lint: disable-next-line(block-timestamp)
        age := cur block.timestamp - latest.Timestamp
        if maxAge > 0 && age > maxAge {
            return false, 5  # EXPIRED
        }
        
// LOW and MEDIUM verdicts are allowed
        if latest.Verdict == types.VerdictLow || latest.Verdict == types.VerdictMedium {
            return true, 0  # ALLOWED
        }
        
// UNKNOWN carries no adverse content and stays allowed
        if latest.Verdict == types.VerdictUnknown {
            return true, 2  # UNKNOWN (no adverse content)
        }
        
        return false, 4  # HONEYPOT
    }
}

// Require that the subject is allowed; reverts if not
func RequireAllowed(subject types.address, maxAge uint64) {
    cur realm {
        allowed, reason := CheckSubject(subject, maxAge)
        if !allowed {
            revert NotAllowed(subject, reason)
        }
    }
}

// Error: ZeroAddress - the subject address is zero
error ZeroAddress()

// Error: NotAllowed - the subject failed the caller's policy; reason is a Reason code
error NotAllowed(address subject, uint8 reason)

// Reason codes returned by CheckSubject
enum Reason {
    ALLOWED = 0,
    NO_RECORD = 1,
    UNKNOWN = 2,
    HIGH = 3,
    HONEYPOT = 4,
    EXPIRED = 5,
    FUTURE_TIMESTAMP = 6,
}

// GuardedSend checks whether a token send is allowed for the given subject
// This is the cross-realm gate: only allow send when the subject's verdict is allowed
func GuardedSend(subject types.address, amount uint64, maxAge uint64) bool {
    cur realm {
        allowed, reason := CheckSubject(subject, maxAge)
        if !allowed {
            return false
        }
// In a full implementation, would also check recipient balance
// and emit the GuardedTransfer event
        return true
    }
}

// Event: GuardedTransfer emitted when a transfer is allowed
event GuardedTransfer(
    subject types.address,
    caller types.address,
    amount uint64,
    maxAge uint64
)
