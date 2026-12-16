// Package diff implements a deterministic, pure-Gno, line-interned, bounded
// Eugene Myers O(ND) Shortest-Edit-Script (SES) diff and patch engine.
//
// Designed as a general-purpose reusable Gno package (gno.land/p/.../diff) for
// living technical specifications, on-chain RFCs, wikis, and executable governance:
//   - Line-interning (string -> int ID) reduces inner-loop comparisons to O(1).
//   - Strict bounds (MaxSpecLines=400, MaxD=128) prevent OOG complexity bombs.
//   - ApplyPatch provides O(N) exact reconstruction: ApplyPatch(a, CreatePatch(a, b)) == b.
//   - ApplyPatchAnchored fast-forwards immutable disjoint hunks across concurrent
//     version bumps via 2-line context anchors while failing closed (ErrPatchConflict)
//     on overlapping edits or ambiguous matches.
//   - VerifyParamBinding machine-verifies that a Markdown diff literally replaces
//     `@param[key] = oldVal` with `@param[key] = newVal`.
package diff

import (
	"errors"
	"strconv"
	"strings"
)

const (
	// MaxSpecLines bounds the line count of any diffed specification document.
	MaxSpecLines = 400
	// MaxD bounds the Myers edit distance D (insertions + deletions).
	MaxD = 128
	// DefaultContextLines is the number of leading/trailing context anchor lines per hunk.
	DefaultContextLines = 2
)

var (
	ErrTooManyLines         = errors.New("diff: document exceeds MaxSpecLines (400)")
	ErrEditDistanceExceeded = errors.New("diff: edit distance exceeds MaxD (128)")
	ErrPatchMismatch        = errors.New("diff: patch does not match base document")
	ErrPatchConflict        = errors.New("diff: anchored patch conflict or ambiguous context")
	ErrEmptyPatch           = errors.New("diff: patch has no hunks")
	ErrParamBindingMismatch = errors.New("diff: patch does not match @param binding")
)

// OpKind identifies an individual Myers Shortest-Edit-Script operation.
type OpKind uint8

const (
	OpEqual OpKind = iota
	OpDelete
	OpInsert
)

// EditOp is one line-level operation in a Shortest-Edit-Script.
type EditOp struct {
	Kind     OpKind
	Line     string
	OldIndex int
	NewIndex int
}

// Hunk represents a contiguous block of deletions and/or insertions anchored
// by up to 2 unchanged leading and trailing context lines from the base text.
type Hunk struct {
	OldStart      int // 0-based index in base document where Deleted begins
	OldCount      int // len(Deleted)
	NewStart      int // 0-based index in target document where Added begins
	NewCount      int // len(Added)
	ContextBefore []string
	Deleted       []string
	Added         []string
	ContextAfter  []string
	AtStart       bool // true if hunk begins at line 0 of the base document
	AtEnd         bool // true if hunk ends at the final line of the base document
}

// Patch is an immutable, inspectable diff artifact produced by CreatePatch.
type Patch struct {
	BaseLineCount   int
	TargetLineCount int
	EditDistance    int
	AddedCount      int
	DeletedCount    int
	Hunks           []Hunk
}

// SplitLines splits text into lines with an exact bijection to JoinLines.
// Empty text "" maps to nil (0 lines); any non-empty text splits on "\n".
func SplitLines(text string) []string {
	if text == "" {
		return nil
	}
	return strings.Split(text, "\n")
}

// JoinLines reconstructs text from lines produced by SplitLines.
func JoinLines(lines []string) string {
	if len(lines) == 0 {
		return ""
	}
	return strings.Join(lines, "\n")
}

// ComputeSES computes the deterministic Eugene Myers O(ND) Shortest-Edit-Script
// between oldLines and newLines using integer line-interning.
func ComputeSES(oldLines, newLines []string) ([]EditOp, int, error) {
	n := len(oldLines)
	m := len(newLines)
	if n > MaxSpecLines || m > MaxSpecLines {
		return nil, 0, ErrTooManyLines
	}

	// Fast paths for empty inputs.
	if n == 0 && m == 0 {
		return nil, 0, nil
	}
	if n == 0 {
		if m > MaxD {
			return nil, 0, ErrEditDistanceExceeded
		}
		ops := make([]EditOp, m)
		for j := 0; j < m; j++ {
			ops[j] = EditOp{Kind: OpInsert, Line: newLines[j], OldIndex: 0, NewIndex: j}
		}
		return ops, m, nil
	}
	if m == 0 {
		if n > MaxD {
			return nil, 0, ErrEditDistanceExceeded
		}
		ops := make([]EditOp, n)
		for i := 0; i < n; i++ {
			ops[i] = EditOp{Kind: OpDelete, Line: oldLines[i], OldIndex: i, NewIndex: 0}
		}
		return ops, n, nil
	}

	// Intern unique line strings to compact integer IDs so diagonal snakes
	// compare ints instead of strings inside the O(ND) search.
	intern := make(map[string]int, n+m)
	nextID := 1
	oldIDs := make([]int, n)
	for i, line := range oldLines {
		id, ok := intern[line]
		if !ok {
			id = nextID
			intern[line] = id
			nextID++
		}
		oldIDs[i] = id
	}
	newIDs := make([]int, m)
	for j, line := range newLines {
		id, ok := intern[line]
		if !ok {
			id = nextID
			intern[line] = id
			nextID++
		}
		newIDs[j] = id
	}

	maxD := n + m
	if maxD > MaxD {
		maxD = MaxD
	}

	offset := maxD
	v := make([]int, 2*maxD+1)
	// trace[d] stores the compact v values from step d-1 for k in [-(d-1), d-1].
	trace := make([][]int, 0, maxD+1)

	foundD := -1
	for d := 0; d <= maxD; d++ {
		// Snapshot previous step's active diagonal range before mutating v.
		if d == 0 {
			trace = append(trace, nil)
		} else {
			prevSpan := 2*(d-1) + 1
			snap := make([]int, prevSpan)
			copy(snap, v[offset-(d-1):offset+(d-1)+1])
			trace = append(trace, snap)
		}

		for k := -d; k <= d; k += 2 {
			var x int
			if d == 0 {
				x = 0
			} else if k == -d || (k != d && v[offset+k-1] < v[offset+k+1]) {
				// Move down (insertion) from diagonal k+1.
				x = v[offset+k+1]
			} else {
				// Move right (deletion) from diagonal k-1.
				x = v[offset+k-1] + 1
			}
			y := x - k
			for x >= 0 && y >= 0 && x < n && y < m && oldIDs[x] == newIDs[y] {
				x++
				y++
			}
			v[offset+k] = x
			if x >= n && y >= m {
				foundD = d
				break
			}
		}
		if foundD >= 0 {
			break
		}
	}

	if foundD < 0 {
		return nil, 0, ErrEditDistanceExceeded
	}

	// Backtrack from (n, m) down to (0, 0) using trace snapshots.
	ops := make([]EditOp, 0, n+foundD)
	x, y := n, m
	for d := foundD; d > 0; d-- {
		prev := trace[d]
		prevOff := d - 1
		k := x - y

		var prevK int
		if k == -d || (k != d && prev[prevOff+k-1] < prev[prevOff+k+1]) {
			prevK = k + 1
		} else {
			prevK = k - 1
		}
		prevX := prev[prevOff+prevK]
		prevY := prevX - prevK

		for x > prevX && y > prevY {
			ops = append(ops, EditOp{
				Kind:     OpEqual,
				Line:     oldLines[x-1],
				OldIndex: x - 1,
				NewIndex: y - 1,
			})
			x--
			y--
		}

		if x == prevX {
			ops = append(ops, EditOp{
				Kind:     OpInsert,
				Line:     newLines[prevY],
				OldIndex: prevX,
				NewIndex: prevY,
			})
		} else {
			ops = append(ops, EditOp{
				Kind:     OpDelete,
				Line:     oldLines[prevX],
				OldIndex: prevX,
				NewIndex: prevY,
			})
		}
		x = prevX
		y = prevY
	}

	for x > 0 && y > 0 {
		ops = append(ops, EditOp{
			Kind:     OpEqual,
			Line:     oldLines[x-1],
			OldIndex: x - 1,
			NewIndex: y - 1,
		})
		x--
		y--
	}

	// Reverse ops into forward document order.
	for i, j := 0, len(ops)-1; i < j; i, j = i+1, j-1 {
		ops[i], ops[j] = ops[j], ops[i]
	}

	return ops, foundD, nil
}

// CreatePatch computes a Myers O(ND) Patch transforming oldText into newText.
func CreatePatch(oldText, newText string) (Patch, error) {
	oldLines := SplitLines(oldText)
	newLines := SplitLines(newText)

	ops, dist, err := ComputeSES(oldLines, newLines)
	if err != nil {
		return Patch{}, err
	}

	patch := Patch{
		BaseLineCount:   len(oldLines),
		TargetLineCount: len(newLines),
		EditDistance:    dist,
	}

	n := len(oldLines)
	i := 0
	for i < len(ops) {
		if ops[i].Kind == OpEqual {
			i++
			continue
		}

		// Collect one contiguous run of Delete/Insert operations.
		oldStart := ops[i].OldIndex
		newStart := ops[i].NewIndex
		var deleted []string
		var added []string

		for i < len(ops) && ops[i].Kind != OpEqual {
			if ops[i].Kind == OpDelete {
				deleted = append(deleted, ops[i].Line)
				patch.DeletedCount++
			} else {
				added = append(added, ops[i].Line)
				patch.AddedCount++
			}
			i++
		}

		oldEnd := oldStart + len(deleted)

		ctxBeforeStart := oldStart - DefaultContextLines
		if ctxBeforeStart < 0 {
			ctxBeforeStart = 0
		}
		var ctxBefore []string
		if oldStart > ctxBeforeStart {
			ctxBefore = make([]string, oldStart-ctxBeforeStart)
			copy(ctxBefore, oldLines[ctxBeforeStart:oldStart])
		}

		ctxAfterEnd := oldEnd + DefaultContextLines
		if ctxAfterEnd > n {
			ctxAfterEnd = n
		}
		var ctxAfter []string
		if ctxAfterEnd > oldEnd {
			ctxAfter = make([]string, ctxAfterEnd-oldEnd)
			copy(ctxAfter, oldLines[oldEnd:ctxAfterEnd])
		}

		patch.Hunks = append(patch.Hunks, Hunk{
			OldStart:      oldStart,
			OldCount:      len(deleted),
			NewStart:      newStart,
			NewCount:      len(added),
			ContextBefore: ctxBefore,
			Deleted:       deleted,
			Added:         added,
			ContextAfter:  ctxAfter,
			AtStart:       oldStart == 0,
			AtEnd:         oldEnd == n,
		})
	}

	return patch, nil
}

// ApplyPatch verifies and applies patch at exact offsets against baseText in O(N).
// Guarantees ApplyPatch(a, CreatePatch(a, b)) == b for all valid documents.
func ApplyPatch(baseText string, patch Patch) (string, error) {
	baseLines := SplitLines(baseText)
	if len(baseLines) != patch.BaseLineCount {
		return "", ErrPatchMismatch
	}
	if len(patch.Hunks) == 0 {
		return baseText, nil
	}

	out := make([]string, 0, patch.TargetLineCount)
	cursor := 0
	for _, h := range patch.Hunks {
		if h.OldStart < cursor || h.OldStart+h.OldCount > len(baseLines) {
			return "", ErrPatchMismatch
		}
		if len(h.Deleted) != h.OldCount || len(h.Added) != h.NewCount {
			return "", ErrPatchMismatch
		}
		// Verify leading context if present.
		if len(h.ContextBefore) > h.OldStart {
			return "", ErrPatchMismatch
		}
		for ci, ctxLine := range h.ContextBefore {
			if baseLines[h.OldStart-len(h.ContextBefore)+ci] != ctxLine {
				return "", ErrPatchMismatch
			}
		}
		// Verify deleted lines match exactly.
		for di, delLine := range h.Deleted {
			if baseLines[h.OldStart+di] != delLine {
				return "", ErrPatchMismatch
			}
		}
		// Verify trailing context if present.
		oldEnd := h.OldStart + h.OldCount
		if oldEnd+len(h.ContextAfter) > len(baseLines) {
			return "", ErrPatchMismatch
		}
		for ci, ctxLine := range h.ContextAfter {
			if baseLines[oldEnd+ci] != ctxLine {
				return "", ErrPatchMismatch
			}
		}

		out = append(out, baseLines[cursor:h.OldStart]...)
		out = append(out, h.Added...)
		cursor = oldEnd
	}
	out = append(out, baseLines[cursor:]...)

	if len(out) > MaxSpecLines {
		return "", ErrTooManyLines
	}
	if len(out) != patch.TargetLineCount {
		return "", ErrPatchMismatch
	}
	return JoinLines(out), nil
}

// ApplyPatchAnchored attempts to apply an immutable patch onto currentText even
// when currentText has advanced via disjoint concurrent commits (e.g., v1 -> v2).
//
// Each hunk is matched uniquely by its [ContextBefore + Deleted + ContextAfter]
// fingerprint against currentText. If any hunk cannot be matched, matches
// ambiguously (>1 site), overlaps another hunk's edit span, or causes the
// document to exceed MaxSpecLines, ApplyPatchAnchored fails closed with
// ErrPatchConflict (or ErrTooManyLines).
//
// Returns the patched text and shifted=true if at least one hunk applied at a
// different line offset than its original OldStart.
func ApplyPatchAnchored(currentText string, patch Patch) (string, bool, error) {
	return applyPatchAnchored(currentText, patch, false)
}

// ApplyPatchUniquelyAnchored requires a unique location even at the original offset.
func ApplyPatchUniquelyAnchored(currentText string, patch Patch) (string, bool, error) {
	return applyPatchAnchored(currentText, patch, true)
}

func applyPatchAnchored(currentText string, patch Patch, requireUnique bool) (string, bool, error) {
	if len(patch.Hunks) == 0 {
		return currentText, false, nil
	}

	// Fast path: if exact-offset application succeeds cleanly AND base line
	// count matches, use ApplyPatch directly (handles repetitive lines cleanly
	// when there is no intervening version drift).
	curLines := SplitLines(currentText)
	if !requireUnique && len(curLines) == patch.BaseLineCount {
		if exact, err := ApplyPatch(currentText, patch); err == nil {
			return exact, false, nil
		}
	}

	// Locate every hunk uniquely against the original curLines before mutating.
	type resolvedHunk struct {
		delStart int
		delEnd   int
		hunk     Hunk
	}
	resolved := make([]resolvedHunk, len(patch.Hunks))
	shifted := false

	for idx, h := range patch.Hunks {
		if len(h.Deleted) != h.OldCount || len(h.Added) != h.NewCount {
			return "", false, ErrPatchConflict
		}
		// Reject unanchored pure-insert hunks on non-empty documents.
		if len(h.Deleted) == 0 && len(h.ContextBefore) == 0 && len(h.ContextAfter) == 0 {
			if !(h.AtStart && h.AtEnd && len(curLines) == 0) {
				return "", false, ErrPatchConflict
			}
		}

		// Pattern is ContextBefore + Deleted + ContextAfter.
		cbLen := len(h.ContextBefore)
		delLen := len(h.Deleted)
		caLen := len(h.ContextAfter)
		patLen := cbLen + delLen + caLen

		if patLen > len(curLines) {
			return "", false, ErrPatchConflict
		}

		startMin := 0
		startMax := len(curLines) - patLen

		// If a hunk had fewer than DefaultContextLines because it sat at BOF/EOF,
		// enforce boundary pinning so it cannot slide into the middle of the doc.
		if h.AtStart && cbLen < DefaultContextLines {
			startMax = 0
		}
		if h.AtEnd && caLen < DefaultContextLines {
			if startMin < len(curLines)-patLen {
				startMin = len(curLines) - patLen
			}
		}

		matchPos := -1
		matches := 0
		for pos := startMin; pos <= startMax; pos++ {
			if matchesHunkPattern(curLines, pos, h) {
				matchPos = pos
				matches++
				if matches > 1 {
					return "", false, ErrPatchConflict
				}
			}
		}
		if matches != 1 {
			return "", false, ErrPatchConflict
		}

		delStart := matchPos + cbLen
		delEnd := delStart + delLen
		if delStart != h.OldStart {
			shifted = true
		}
		resolved[idx] = resolvedHunk{
			delStart: delStart,
			delEnd:   delEnd,
			hunk:     h,
		}
	}

	// Verify strict monotonic non-overlapping order across all resolved hunks.
	for i := 1; i < len(resolved); i++ {
		if resolved[i].delStart < resolved[i-1].delEnd {
			return "", false, ErrPatchConflict
		}
		// Two pure-insert hunks landing on the exact same line are ambiguous.
		if resolved[i].delStart == resolved[i-1].delEnd &&
			resolved[i].delStart == resolved[i].delEnd &&
			resolved[i-1].delStart == resolved[i-1].delEnd {
			return "", false, ErrPatchConflict
		}
	}

	// Single-pass splice into output slice.
	out := make([]string, 0, len(curLines)+patch.AddedCount-patch.DeletedCount)
	cursor := 0
	for _, r := range resolved {
		out = append(out, curLines[cursor:r.delStart]...)
		out = append(out, r.hunk.Added...)
		cursor = r.delEnd
	}
	out = append(out, curLines[cursor:]...)

	if len(out) > MaxSpecLines {
		return "", false, ErrTooManyLines
	}
	return JoinLines(out), shifted, nil
}

func matchesHunkPattern(lines []string, pos int, h Hunk) bool {
	p := pos
	for _, l := range h.ContextBefore {
		if lines[p] != l {
			return false
		}
		p++
	}
	for _, l := range h.Deleted {
		if lines[p] != l {
			return false
		}
		p++
	}
	for _, l := range h.ContextAfter {
		if lines[p] != l {
			return false
		}
		p++
	}
	return true
}

// ParseParamLine parses a canonical specification parameter directive of the
// form `@param[Key] = Value` (trimmed of surrounding whitespace).
func ParseParamLine(line string) (key, val string, ok bool) {
	s := strings.TrimSpace(line)
	if !strings.HasPrefix(s, "@param[") {
		return "", "", false
	}
	rest := s[len("@param["):]
	closeIdx := strings.Index(rest, "]")
	if closeIdx <= 0 {
		return "", "", false
	}
	key = strings.TrimSpace(rest[:closeIdx])
	if key == "" {
		return "", "", false
	}
	after := strings.TrimSpace(rest[closeIdx+1:])
	if !strings.HasPrefix(after, "=") {
		return "", "", false
	}
	val = strings.TrimSpace(after[1:])
	if val == "" {
		return "", "", false
	}
	return key, val, true
}

// FindParamValue scans a Markdown specification for `@param[paramKey] = value`.
// Returns (value, count, found). Executable specs should enforce count == 1.
func FindParamValue(text, paramKey string) (string, int, bool) {
	lines := SplitLines(text)
	var foundVal string
	count := 0
	for _, line := range lines {
		k, v, ok := ParseParamLine(line)
		if ok && k == paramKey {
			foundVal = v
			count++
		}
	}
	return foundVal, count, count > 0
}

// VerifyParamBinding machine-verifies that patch literally deletes exactly one
// `@param[paramKey] = expectedOldVal` line and inserts exactly one
// `@param[paramKey] = proposedNewVal` line, with zero conflicting mutations to
// paramKey elsewhere in the patch. Defeats "Liar Patch" bait-and-switch attacks.
func VerifyParamBinding(patch Patch, paramKey, expectedOldVal, proposedNewVal string) error {
	if paramKey == "" || expectedOldVal == "" || proposedNewVal == "" || expectedOldVal == proposedNewVal {
		return ErrParamBindingMismatch
	}
	delMatches := 0
	addMatches := 0
	delOther := 0
	addOther := 0

	for _, h := range patch.Hunks {
		for _, line := range h.Deleted {
			k, v, ok := ParseParamLine(line)
			if ok && k == paramKey {
				if v == expectedOldVal {
					delMatches++
				} else {
					delOther++
				}
			}
		}
		for _, line := range h.Added {
			k, v, ok := ParseParamLine(line)
			if ok && k == paramKey {
				if v == proposedNewVal {
					addMatches++
				} else {
					addOther++
				}
			}
		}
	}

	if delMatches != 1 || addMatches != 1 || delOther != 0 || addOther != 0 {
		return ErrParamBindingMismatch
	}
	return nil
}

// FormatUnifiedDiff renders patch as a standard unified diff suitable for
// Markdown ```diff fences in gnoweb and Web Studio diff inspectors.
func FormatUnifiedDiff(patch Patch, oldLabel, newLabel string) string {
	var b strings.Builder
	if oldLabel == "" {
		oldLabel = "a/spec.md"
	}
	if newLabel == "" {
		newLabel = "b/spec.md"
	}
	b.WriteString("--- ")
	b.WriteString(oldLabel)
	b.WriteString("\n+++ ")
	b.WriteString(newLabel)
	b.WriteString("\n")

	for _, h := range patch.Hunks {
		ctxStartOld := h.OldStart - len(h.ContextBefore)
		ctxStartNew := h.NewStart - len(h.ContextBefore)
		if ctxStartNew < 0 {
			ctxStartNew = 0
		}
		spanOld := len(h.ContextBefore) + h.OldCount + len(h.ContextAfter)
		spanNew := len(h.ContextBefore) + h.NewCount + len(h.ContextAfter)

		b.WriteString("@@ -")
		b.WriteString(strconv.Itoa(ctxStartOld + 1))
		b.WriteString(",")
		b.WriteString(strconv.Itoa(spanOld))
		b.WriteString(" +")
		b.WriteString(strconv.Itoa(ctxStartNew + 1))
		b.WriteString(",")
		b.WriteString(strconv.Itoa(spanNew))
		b.WriteString(" @@\n")

		for _, l := range h.ContextBefore {
			b.WriteString(" ")
			b.WriteString(l)
			b.WriteString("\n")
		}
		for _, l := range h.Deleted {
			b.WriteString("-")
			b.WriteString(l)
			b.WriteString("\n")
		}
		for _, l := range h.Added {
			b.WriteString("+")
			b.WriteString(l)
			b.WriteString("\n")
		}
		for _, l := range h.ContextAfter {
			b.WriteString(" ")
			b.WriteString(l)
			b.WriteString("\n")
		}
	}
	return b.String()
}
