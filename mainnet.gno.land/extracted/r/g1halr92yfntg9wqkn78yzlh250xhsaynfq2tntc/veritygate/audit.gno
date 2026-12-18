package veritygate

package veritygate
// VerityGate Audit Log (gno.land/r/nt/avl/v0)
// VerityGate append-only audit log + Markdown dashboard
// Uses gno.land/p/nt/avl/v0 for persistent state

import (
    gno.land/p/nt/avl/v0 as avl
    gno.land/r/veritytypes as types
    gno.land/w/cur
    gno.land/web/gnoweb v0 as gnoweb
)

// Audit log entries stored in AVL tree
var auditTree *avl.Tree = avl.New()

// AuditEntry represents one entry in the append-only log
type AuditEntry struct {
    Index       uint64
    Subject     types.address
    Verdict     types.Verdict
    EvidenceHash types.EvidenceHash
    ObservedBlock uint64
    Timestamp   uint64
    Recorder    types.address
    Description string
}

// Append a new audit entry
func AppendAuditEntry(subject types.address, verdict types.Verdict, evidenceHash types.EvidenceHash, 
    observedBlock uint64, recorder types.address, description string) uint64 {
    cur realm {
// Get current count from tree
        count := auditTree.Count()
        
// Create new entry
        entry := types.AuditEntry{
            Index:       count,
            Subject:     subject,
            Verdict:     verdict,
            EvidenceHash: evidenceHash,
            ObservedBlock: observedBlock,
            Timestamp:   cur block.timestamp,
            Recorder:    recorder,
            Description: description,
        }
        
// Append to AVL tree
        auditTree.Insert(types.address(count), entry)
        
// Render Markdown dashboard (fire-and-forget)
        go RenderAuditDashboard()
        
        return count
    }
}

// Render the audit dashboard as Markdown
func RenderAuditDashboard() {
    cur realm {
// Collect all entries from the AVL tree
        var entries []types.AuditEntry
        auditTree.ForEach(func(key avl.Key, value interface{}) {
            entry, _ := value.(types.AuditEntry)
            entries = append(entries, entry)
        })
        
// Sort by index (should already be sorted by AVL key)
// Generate Markdown content
        var md gnoweb.Markdown
        md.Header(1, "VerityGate Audit Log")
        md.Header(2, "Total Entries: " + strconv.Itoa(len(entries)))
        
        for _, entry := range entries {
            md.Header(3, fmt.Sprintf("Entry #%d", entry.Index))
            md.Body("Subject: " + entry.Subject.String())
            md.Body("Verdict: " + strconv.Itoa(int(entry.Verdict)))
            md.Body("Timestamp: " + strconv.Itoa(int(entry.Timestamp)))
            md.Body("Recorder: " + entry.Recorder.String())
            if entry.Description != "" {
                md.Body("Description: " + entry.Description)
            }
            md.Body("---")
        }
        
// Publish the dashboard via gnoweb
        gnoweb.Publish("/audit-dashboard", md.String())
    }
}

// Get audit entry by index
func GetAuditEntry(index uint64) types.AuditEntry {
    cur realm {
        var defaultEntry types.AuditEntry
        var key types.address = types.address(index)
        var found bool
        
        _, found = auditTree.Get(key)
        if found {
            return auditTree.Get(key).(types.AuditEntry)
        }
        
        return defaultEntry
    }
}

// Count total audit entries
func AuditCount() uint64 {
    return auditTree.Count()
}
