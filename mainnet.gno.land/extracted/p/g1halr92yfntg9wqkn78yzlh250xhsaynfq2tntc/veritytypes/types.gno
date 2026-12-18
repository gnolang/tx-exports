package veritytypes

package veritytypes
// VerityGate Types (gno.land/p/nt/avl/v0)
// Pure types for VerityGate - Solidity VerdictRegistry type definitions, adapted for Gno.land

// Status constants: 0=UNKNOWN, 1=CLEARED, 2=CAUTION, 3=BLOCKED
const (
    StatusUnknown = 0
    StatusCleared = 1
    StatusCaution = 2
    StatusBlocked = 3
)

// Verdict enum: mapped to Status values
const (
    VerdictUnknown = 0
    VerdictLow = 1
    VerdictMedium = 2
    VerdictHigh = 3
    VerdictHoneypot = 4
)

// Policy holds the freshness and spend validation logic
type Policy struct {
    CurrentHeight uint64
    TTLSeconds    uint64
}

// Evidence holds the SHA-256 committed evidence document
type Evidence struct {
    Hash    [32]byte
    Document string
    Timestamp uint64
    Observer  string
}

// RegistryState holds the global state of the verdict registry
type RegistryState struct {
    Records    map[[20]byte]Record
    TotalRecords uint64
    RecordCounts map[[20]byte]uint64
    Recorder     address
}

// Record holds a single verdict record
type Record struct {
    Verdict     uint8
    ObservedBlock uint64
    Timestamp   uint64
    EvidenceHash [32]byte
}

// Address is a 20-byte Ethereum-style address
type address [20]byte

// ChainHeight is the current block height
type ChainHeight uint64

// PolicyResult is the result of policy evaluation
type PolicyResult struct {
    Allowed     bool
    Reason      uint8  # 0=ALLOWED, 1=NO_RECORD, 2=UNKNOWN, 3=HIGH, 4=HONEYPOT, 5=EXPIRED, 6=FUTURE_TIMESTAMP
    Score       uint8
}
