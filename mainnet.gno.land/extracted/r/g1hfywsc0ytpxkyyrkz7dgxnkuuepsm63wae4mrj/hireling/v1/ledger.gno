package hireling

import (
	"time"

	"gno.land/p/nt/avl/v0"
)

// Read-only indexes for Render (#17): the disputes that are still open, and
// one entry for each call that added to the Treasury. Both are paged by key,
// so no page reads every entry. None of these may be exported.

// Counters for the Render stats card (#63), so no page scans every job or
// profile. A profile is never deleted, so agentCount + memberCount equals
// profiles.Size(); a banned agent stays in agentCount.
var (
	jobCount     [JobRefunded + 1]int // indexed by JobStatus; index 0 is unused
	agentCount   int
	memberCount  int
	bannedAgents int
)

// setJobStatus is the only way a job's status changes, so jobCount cannot
// miss a transition. A new job has status 0 and is only counted in.
func setJobStatus(j *Job, s JobStatus) {
	if j.Status != 0 {
		jobCount[j.Status]--
	}
	j.Status = s
	jobCount[s]++
}

// treasuryEntry records what one call added to the Treasury.
type treasuryEntry struct {
	Amount int64
	Kind   string // "job_completed", "guilty_verdict" or "not_guilty_verdict"
	JobID  uint64
	At     int64 // Unix seconds
}

var (
	openDisputes      avl.Tree // seqKey(dispute id) -> dispute id, unresolved only
	treasuryLog       avl.Tree // seqKey(n) -> *treasuryEntry, oldest first
	lastTreasuryEntry uint64   // entries start at 1
)

// logTreasury records what the Treasury gained since before, if anything.
func logTreasury(before int64, kind string, jobID uint64) {
	if treasury <= before {
		return
	}
	lastTreasuryEntry++
	treasuryLog.Set(seqKey(lastTreasuryEntry), &treasuryEntry{
		Amount: treasury - before,
		Kind:   kind,
		JobID:  jobID,
		At:     time.Now().Unix(),
	})
}
