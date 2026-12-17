package stele

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/nt/avl/v0"
)

const maxChangesPage = 100

// changes holds every deletion and modification by id. Ids start at 1 and
// are never removed, so the change with id n is at offset n-1.
var changes = avl.NewTree()

// Change is a deletion or a modification between two certified receipts of
// the same capture, with the same normalization version.
type Change struct {
	ID             uint64
	Kind           string // "deleted" or "modified"
	CaptureID      uint64
	WindowStart    int64 // the receipt that saw the change
	PreviousWindow int64 // the receipt before it
}

// recordChange compares a new certified receipt with the state of its capture
// before it, and records and emits a change when the page was deleted or
// modified. Another normVersion is a new baseline, and an unavailable account
// is never a deletion.
func recordChange(before, after *CaptureRecord) {
	if before.LastStatus != statusAvailable || before.LastNormVersion != after.LastNormVersion {
		return
	}
	// SubmitReceipt rejects a receipt that changes nothing, so two available
	// receipts with the same normVersion have different texts.
	var kind string
	switch after.LastStatus {
	case statusDeleted:
		kind = "deleted"
	case statusAvailable:
		kind = "modified"
	default:
		return
	}
	change := &Change{
		ID:             uint64(changes.Size()) + 1,
		Kind:           kind,
		CaptureID:      after.ID,
		WindowStart:    after.LastWindow,
		PreviousWindow: before.LastWindow,
	}
	changes.Set(captureKey(change.ID), change)
	chain.Emit("ContentChanged",
		"changeID", strconv.FormatUint(change.ID, 10),
		"listID", strconv.FormatUint(after.ListID, 10),
		"id", strconv.FormatUint(after.ID, 10),
		"url", after.URL,
		"kind", kind,
		"windowStart", strconv.FormatInt(change.WindowStart, 10),
		"previousWindow", strconv.FormatInt(change.PreviousWindow, 10),
	)
}

// Changes lists deletions and modifications with an id greater than afterID,
// in id order, one line per change as described in docs/CONTRACT.md.
func Changes(afterID uint64, limit int) string {
	if limit <= 0 || afterID >= uint64(changes.Size()) {
		return ""
	}
	if limit > maxChangesPage {
		limit = maxChangesPage
	}
	var b strings.Builder
	changes.IterateByOffset(int(afterID), limit, func(_ string, value any) bool {
		c := value.(*Change)
		record := getCapture(c.CaptureID)
		b.WriteString(strings.Join([]string{
			strconv.FormatUint(c.ID, 10),
			c.Kind,
			strconv.FormatUint(c.CaptureID, 10),
			strconv.FormatInt(c.WindowStart, 10),
			strconv.FormatInt(c.PreviousWindow, 10),
			strconv.FormatUint(record.ListID, 10),
			record.URL,
		}, " "))
		b.WriteByte('\n')
		return false
	})
	return b.String()
}
