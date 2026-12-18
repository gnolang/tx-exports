package veritygate

package veritygate
// VerityGate Verdict Registry (gno.land/r/nt/avl/v0)
// VerityGate Verdict Registry - pure Gno implementation
// Uses gno.land/p/nt/avl/v0 for persistent state

import (
    gno.land/p/nt/avl/v0 as avl
    gno.land/r/veritytypes as types
    gno.land/w/cur
)

// Global registry state stored in AVL tree
var (
    registryState types.RegistryState
    registryTree  *avl.Tree = avl.New()
)

// Initialize the registry with a recorder address
func InitRecorder(recorder types.address) {
    registryState.Recorder = recorder
    registryTree.Insert(recorder, types.Record{})
}

// Record one verdict for a subject address
func RecordVerdict(subject types.address, verdict types.Verdict, evidenceHash types.EvidenceHash, observedBlock uint64) {
    cur realm {
// Get existing record or zero value
        var record types.Record
        
// Update the record
        record.Verdict = uint8(verdict)
        record.ObservedBlock = observedBlock
        record.Timestamp = cur block.timestamp
        record.EvidenceHash = evidenceHash
        
// Store in AVL tree
        registryTree.Insert(subject, record)
        
// Emit event
        emit VerdictRecorded(subject, verdict, evidenceHash, observedBlock, cur block.timestamp)
    }
}

// Record a batch of verdicts
func RecordBatch(entries []types.Entry) {
    cur realm {
        if len(entries) == 0 {
            emit EmptyBatch()
            return
        }
        if len(entries) > 50 {
            emit BatchTooLarge(uint64(len(entries)), 50)
            return
        }
        
        for _, entry := range entries {
            RecordVerdict(entry.Subject, entry.Verdict, entry.EvidenceHash, entry.ObservedBlock)
        }
        
        registryState.TotalRecords += uint64(len(entries))
    }
}

// Get the latest record for a subject
func LatestRecord(subject types.address) types.Record {
    cur realm {
        var defaultRecord types.Record
        var found bool
        
// Try to find the record in the AVL tree
        _, found = registryTree.Get(subject)
        if found {
            return registryTree.Get(subject).(types.Record)
        }
        
        return defaultRecord
    }
}

// Check whether a subject has an recorded verdict
func HasRecord(subject types.address) bool {
    cur realm {
        _, found := registryTree.Get(subject)
        return found
    }
}

// Get the recorder address
func GetRecorder() types.address {
    return registryState.Recorder
}

// Event: VerdictRecorded emitted for every recorded verdict
event VerdictRecorded(
    subject types.address,
    verdict types.Verdict,
    evidenceHash types.EvidenceHash,
    observedBlock uint64,
    timestamp uint64
)

// Error: ZeroAddress - subject or recorder address is zero
error ZeroAddress()

// Error: ZeroEvidenceHash - evidence hash is zero, reserved for never-recorded subjects
error ZeroEvidenceHash()

// Error: NotRecorder - the caller is not the current recorder
error NotRecorder()

// Modifier: only restricts verdict recording to the current recorder
modifier onlyRecorder() {
    if cur msg.sender != registryState.Recorder {
        revert NotRecorder()
    }
    _
}
