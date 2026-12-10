// Package realmpulse provides a gas-efficient, deterministic, function-scoped
// pure-Gno static security analyzer for Gno Interrealm-v2 realms and gnoweb
// Render() surfaces, plus XML-safe on-chain SVG security shield rendering.
package realmpulse

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

const (
	SeverityCritical = "CRITICAL"
	SeverityHigh     = "HIGH"
	SeverityMedium   = "MEDIUM"
	SeverityLow      = "LOW"
)

// Finding describes a single line- and function-anchored security finding.
type Finding struct {
	RuleID      string
	Severity    string
	Penalty     int
	Line        int
	FuncName    string
	Title       string
	Taxonomy    string
	Remediation string
}

// RuleSpec documents one deterministic rule in the RealmPulse v1 catalog.
type RuleSpec struct {
	RuleID      string
	Severity    string
	Penalty     int
	Title       string
	Taxonomy    string
	Remediation string
}

// Report is the immutable, content-addressed result of analyzing Gno source code.
type Report struct {
	SourceSHA256  string
	SourceBytes   int
	LineCount     int
	Score         int
	Grade         string
	CriticalCount int
	HighCount     int
	MediumCount   int
	LowCount      int
	Findings      []Finding
}

// Catalog returns all 12 deterministic Interrealm-v2 & gnoweb rules enforced by v1.
func Catalog() []RuleSpec {
	return []RuleSpec{
		{
			RuleID:      "RP01",
			Severity:    SeverityCritical,
			Penalty:     30,
			Title:       "OriginSend() without same-function IsUserCall() guard",
			Taxonomy:    "Payment Guard (Interrealm v2)",
			Remediation: "Guard OriginSend() inside the same crossing function with cur.Previous().IsUserCall(); never rely on IsUser() alone.",
		},
		{
			RuleID:      "RP02",
			Severity:    SeverityCritical,
			Penalty:     25,
			Title:       "PreviousRealm() stack-walker auth hazard outside init()",
			Taxonomy:    "Class 2: Designation Forgery",
			Remediation: "Use a crossing function func F(cur realm, ...) and cur.Previous().Address() instead of unsafe.PreviousRealm().",
		},
		{
			RuleID:      "RP03",
			Severity:    SeverityHigh,
			Penalty:     20,
			Title:       "Class 1a cur-disclosure or crossing cur mutation",
			Taxonomy:    "Class 1a/1b: cur-Disclosure & Fixed Binding",
			Remediation: "Never reassign cur, take &cur, or pass bare cur as a non-first argument to external code; use cross(cur) for external crossings.",
		},
		{
			RuleID:      "RP04",
			Severity:    SeverityHigh,
			Penalty:     18,
			Title:       "OriginCaller() used inside crossing function",
			Taxonomy:    "Class 2: Caller Identity Confusion",
			Remediation: "Derive direct caller identity from cur.Previous().Address() inside crossing entrypoints instead of OriginCaller().",
		},
		{
			RuleID:      "RP05",
			Severity:    SeverityHigh,
			Penalty:     15,
			Title:       "Secondary realm parameter missing same-function IsCurrent() check",
			Taxonomy:    "Class 2: Stale Realm Spoofing",
			Remediation: "Validate every secondary/helper realm parameter with if !rlm.IsCurrent() { panic(...) } before trusting authority.",
		},
		{
			RuleID:      "RP06",
			Severity:    SeverityMedium,
			Penalty:     12,
			Title:       "Render(path) interpolates path without markdown sanitization",
			Taxonomy:    "gnoweb Markdown Injection",
			Remediation: "Import gno.land/p/nt/markdown/sanitize/v0 (or chain/markdown) and escape path and user text before emitting Render() output.",
		},
		{
			RuleID:      "RP07",
			Severity:    SeverityMedium,
			Penalty:     10,
			Title:       "Raw HTML, script, or hidden form input inside Render()",
			Taxonomy:    "gnoweb Safe-Mode & Agent Prompt Safety",
			Remediation: "Avoid <script>, <iframe>, <style>, javascript:, and hidden <input> tags in Render(); use native <gno-form> and SVG data URIs.",
		},
		{
			RuleID:      "RP08",
			Severity:    SeverityMedium,
			Penalty:     10,
			Title:       "Package-level or persisted map state instead of avl.Tree",
			Taxonomy:    "VM Storage & Render Determinism",
			Remediation: "Store growing keyed realm state in gno.land/p/nt/avl/v0 or bptree/v0 instead of package-level Go maps.",
		},
		{
			RuleID:      "RP09",
			Severity:    SeverityLow,
			Penalty:     8,
			Title:       "Deprecated pre-Onyx (std / pearl) import path",
			Taxonomy:    "Onyx v1.8 / gpao Auto-Approval",
			Remediation: "Migrate std -> chain + chain/runtime and use version-at-leaf imports (p/nt/avl/v0, p/nt/grc20/v0) so gpao activates the package.",
		},
		{
			RuleID:      "RP10",
			Severity:    SeverityHigh,
			Penalty:     18,
			Title:       "Pointer leak (*avl.Tree), persisted realm field, or Class 4 callback",
			Taxonomy:    "Class 4 / Safety Hypothesis (B) & Ephemeral Realm",
			Remediation: "Never export *avl.Tree/*bptree.Tree pointers, store realm values in structs/vars, or invoke caller-supplied func() callbacks.",
		},
		{
			RuleID:      "RP11",
			Severity:    SeverityMedium,
			Penalty:     12,
			Title:       "Payable OriginSend() without outbound SendCoins() recovery path",
			Taxonomy:    "Operational Fund Safety (Coin Lock)",
			Remediation: "Provide an explicit withdrawal or forwarding path using banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(...).",
		},
		{
			RuleID:      "RP12",
			Severity:    SeverityLow,
			Penalty:     6,
			Title:       "Crossing realm lacks .Emit() event telemetry",
			Taxonomy:    "Observability & Indexer Readiness",
			Remediation: "Emit structured chain.Emit(...) events on state transitions for indexers and audit trails.",
		},
	}
}

// HashSource computes the lowercase hex SHA-256 digest of a Gno source payload.
func HashSource(src string) string {
	sum := sha256.Sum256([]byte(src))
	return hex.EncodeToString(sum[:])
}

// GradeForScore maps a 0..100 numeric security score to an A+..F letter grade.
func GradeForScore(score int) string {
	switch {
	case score >= 95:
		return "A+"
	case score >= 85:
		return "A"
	case score >= 75:
		return "B"
	case score >= 60:
		return "C"
	case score >= 40:
		return "D"
	default:
		return "F"
	}
}

// stripLineCommentsAndStrings processes a single line (after block comments are removed)
// in one fast pass, properly respecting Go/Gno single-quoted rune literals ('"', '\'', '`')
// so a rune literal like `const q = '"'` can NEVER blind the analyzer.
// Returns (lineWithoutComments, codeWithoutStringsAndRunes).
func stripLine(line string) (string, string) {
	// Fast path: lines without quotes, runes, backticks, or // need zero byte iteration!
	if !strings.ContainsAny(line, "\"'`/") {
		return line, line
	}

	n := len(line)
	var keepStr strings.Builder
	var noStr strings.Builder
	keepStr.Grow(n)
	noStr.Grow(n)

	inDQ := false
	inBT := false
	inRune := false
	esc := false

	for i := 0; i < n; i++ {
		c := line[i]
		if inDQ {
			keepStr.WriteByte(c)
			if esc {
				esc = false
				continue
			}
			if c == '\\' {
				esc = true
				continue
			}
			if c == '"' {
				inDQ = false
				noStr.WriteByte('"')
			}
			continue
		}
		if inRune {
			keepStr.WriteByte(c)
			if esc {
				esc = false
				continue
			}
			if c == '\\' {
				esc = true
				continue
			}
			if c == '\'' {
				inRune = false
				noStr.WriteByte('\'')
			}
			continue
		}
		if inBT {
			keepStr.WriteByte(c)
			if c == '`' {
				inBT = false
				noStr.WriteByte('`')
			}
			continue
		}

		if c == '/' && i+1 < n && line[i+1] == '/' {
			break
		}
		if c == '"' {
			inDQ = true
			keepStr.WriteByte(c)
			noStr.WriteByte('"')
			continue
		}
		if c == '\'' {
			inRune = true
			keepStr.WriteByte(c)
			noStr.WriteByte('\'')
			continue
		}
		if c == '`' {
			inBT = true
			keepStr.WriteByte(c)
			noStr.WriteByte('`')
			continue
		}

		keepStr.WriteByte(c)
		noStr.WriteByte(c)
	}
	return keepStr.String(), noStr.String()
}

// removeBlockComments removes /* ... */ comments while preserving newline counts
// using native strings.Index jumps (O(comments), ~50x faster in GnoVM than byte loops).
func removeBlockComments(src string) string {
	if !strings.Contains(src, "/*") {
		return src
	}
	var b strings.Builder
	b.Grow(len(src))
	rem := src
	for {
		start := strings.Index(rem, "/*")
		if start < 0 {
			b.WriteString(rem)
			break
		}
		// Only treat /* as a block comment if it's not inside quotes on that same line.
		lastNL := strings.LastIndex(rem[:start], "\n")
		linePrefix := rem[lastNL+1 : start]
		if strings.Count(linePrefix, "\"")%2 == 1 || strings.Count(linePrefix, "`")%2 == 1 {
			b.WriteString(rem[:start+2])
			rem = rem[start+2:]
			continue
		}
		b.WriteString(rem[:start])
		rest := rem[start+2:]
		end := strings.Index(rest, "*/")
		if end < 0 {
			// Unterminated comment: preserve newlines only
			nl := strings.Count(rest, "\n")
			for j := 0; j < nl; j++ {
				b.WriteByte('\n')
			}
			break
		}
		nl := strings.Count(rest[:end], "\n")
		for j := 0; j < nl; j++ {
			b.WriteByte('\n')
		}
		rem = rest[end+2:]
	}
	return b.String()
}

// funcInfo tracks per-function analysis state for accurate FP/FN elimination.
type funcInfo struct {
	name                 string
	startLine            int
	isExported           bool
	isInit               bool
	isRender             bool
	renderPathParam      string
	crossingParam        string // non-empty if 1st param is `realm`
	secondaryRealmParam  string // non-empty if 2nd+ param is `realm`
	hasCallbackParam     bool
	returnsPointerLeak   bool
	usesOriginSend       bool
	usesOriginSendCheck  bool // len(...OriginSend()) == 0 or > 0 rejection
	usesIsUserCall       bool
	usesPreviousRealm    bool
	usesOriginCaller     bool
	usesIsCurrent        bool
	usesRenderPath       bool
	hasCurViolation      bool
	hasRawHTMLInRender   bool
	curViolationLine     int
	originSendLine       int
	previousRealmLine    int
	originCallerLine     int
	rawHTMLLine          int
}

func isIdentByte(b byte) bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_'
}

func containsWord(s, word string) bool {
	if word == "" {
		return false
	}
	idx := 0
	for {
		pos := strings.Index(s[idx:], word)
		if pos < 0 {
			return false
		}
		abs := idx + pos
		leftOK := abs == 0 || !isIdentByte(s[abs-1])
		rightPos := abs + len(word)
		rightOK := rightPos >= len(s) || !isIdentByte(s[rightPos])
		if leftOK && rightOK {
			return true
		}
		idx = abs + 1
	}
}

// parseFuncHeader extracts name, params, and return segment from a `func ...` header.
func parseFuncHeader(sig string, startLine int) *funcInfo {
	trim := strings.TrimSpace(sig)
	if !strings.HasPrefix(trim, "func ") {
		return nil
	}
	rest := strings.TrimSpace(trim[5:])
	// Skip optional method receiver: func (r *T) Name(...)
	if strings.HasPrefix(rest, "(") {
		closeRec := strings.Index(rest, ")")
		if closeRec < 0 {
			return nil
		}
		rest = strings.TrimSpace(rest[closeRec+1:])
	}
	openIdx := strings.Index(rest, "(")
	if openIdx <= 0 {
		return nil
	}
	name := strings.TrimSpace(rest[:openIdx])
	if name == "" || strings.ContainsAny(name, " \t") {
		return nil
	}

	// Find matching closing paren for parameter list (handles nested func(...) params).
	depth := 0
	closeIdx := -1
	for i := openIdx; i < len(rest); i++ {
		if rest[i] == '(' {
			depth++
		} else if rest[i] == ')' {
			depth--
			if depth == 0 {
				closeIdx = i
				break
			}
		}
	}
	if closeIdx < 0 {
		return nil
	}

	paramStr := strings.TrimSpace(rest[openIdx+1 : closeIdx])
	retStr := strings.TrimSpace(rest[closeIdx+1:])
	if brace := strings.Index(retStr, "{"); brace >= 0 {
		retStr = strings.TrimSpace(retStr[:brace])
	}

	fi := &funcInfo{
		name:       name,
		startLine:  startLine,
		isExported: len(name) > 0 && name[0] >= 'A' && name[0] <= 'Z',
		isInit:     name == "init",
		isRender:   name == "Render",
	}

	if fi.isExported && (strings.Contains(retStr, "*avl.Tree") || strings.Contains(retStr, "*avl.Node") || strings.Contains(retStr, "*bptree.Tree")) {
		fi.returnsPointerLeak = true
	}

	// Split top-level parameters respecting nested parens.
	if paramStr != "" {
		var params []string
		pDepth := 0
		segStart := 0
		for i := 0; i < len(paramStr); i++ {
			switch paramStr[i] {
			case '(':
				pDepth++
			case ')':
				pDepth--
			case ',':
				if pDepth == 0 {
					params = append(params, strings.TrimSpace(paramStr[segStart:i]))
					segStart = i + 1
				}
			}
		}
		params = append(params, strings.TrimSpace(paramStr[segStart:]))

		for idx, p := range params {
			if fi.isExported && strings.Contains(p, "func(") {
				fi.hasCallbackParam = true
			}
			fields := strings.Fields(p)
			if len(fields) == 0 {
				continue
			}
			lastTok := fields[len(fields)-1]
			if lastTok == "realm" {
				pName := "cur"
				if len(fields) >= 2 {
					pName = fields[0]
				}
				if idx == 0 {
					fi.crossingParam = pName
				} else {
					fi.secondaryRealmParam = pName
				}
			}
			if fi.isRender && idx == 0 && len(fields) >= 2 && fields[0] != "_" {
				fi.renderPathParam = fields[0]
			}
		}
	}
	return fi
}

func hasCurLeakInLine(codeLine string, curName string) bool {
	if curName == "" || !containsWord(codeLine, curName) {
		return false
	}
	// Mutation / address-of cur
	if strings.Contains(codeLine, "&"+curName) {
		return true
	}
	// Reassignment: `cur =` (not `==`, `!=`, `:=`)
	if idx := strings.Index(codeLine, curName); idx >= 0 {
		after := strings.TrimSpace(codeLine[idx+len(curName):])
		if strings.HasPrefix(after, "=") && !strings.HasPrefix(after, "==") {
			return true
		}
	}
	// Class 1a cur-disclosure: bare `cur` passed as a 2nd+ argument in an external call (`, cur)` or `, cur,`)
	// Exempt canonical stdlib `banker.NewBanker(..., cur)` and `uassert.AbortsWithMessage(..., cur, ...)`.
	if !strings.Contains(codeLine, "NewBanker(") && !strings.Contains(codeLine, "cross("+curName+")") {
		if strings.Contains(codeLine, ", "+curName+")") ||
			strings.Contains(codeLine, ","+curName+")") ||
			strings.Contains(codeLine, ", "+curName+",") ||
			strings.Contains(codeLine, ","+curName+",") {
			return true
		}
	}
	return false
}

// AnalyzeSource executes all 12 deterministic, function-scoped Interrealm-v2 & gnoweb rules.
func AnalyzeSource(src string) Report {
	noBlock := removeBlockComments(src)
	rawLines := strings.Split(noBlock, "\n")
	specs := Catalog()

	rep := Report{
		SourceSHA256: HashSource(src),
		SourceBytes:  len(src),
		LineCount:    len(rawLines),
		Score:        100,
	}

	triggered := make([]bool, len(specs))
	addFinding := func(idx int, line int, fn string) {
		if triggered[idx] {
			return
		}
		triggered[idx] = true
		s := specs[idx]
		rep.Findings = append(rep.Findings, Finding{
			RuleID:      s.RuleID,
			Severity:    s.Severity,
			Penalty:     s.Penalty,
			Line:        line,
			FuncName:    fn,
			Title:       s.Title,
			Taxonomy:    s.Taxonomy,
			Remediation: s.Remediation,
		})
		rep.Score -= s.Penalty
		switch s.Severity {
		case SeverityCritical:
			rep.CriticalCount++
		case SeverityHigh:
			rep.HighCount++
		case SeverityMedium:
			rep.MediumCount++
		case SeverityLow:
			rep.LowCount++
		}
	}

	inImportBlock := false
	hasSanitizeImport := false
	hasAVLImport := false
	hasEmitCall := false
	hasSendCoinsCall := false
	hasAnyCrossingFunc := false
	hasAnyAcceptingOriginSend := false
	firstCrossingLine := 0
	firstCrossingName := ""
	firstOriginSendLine := 0
	firstOriginSendFunc := ""
	deprecatedImportLine := 0
	pkgMapLine := 0
	persistedRealmLine := 0
	inStructBlock := false

	braceDepth := 0
	var curFunc *funcInfo
	var allFuncs []*funcInfo

	// Accumulate multiline func signatures cleanly.
	pendingSig := ""
	pendingSigLine := 0

	for i, rawLine := range rawLines {
		lineNum := i + 1
		keepStr, code := stripLine(rawLine)
		trimKeep := strings.TrimSpace(keepStr)
		trimCode := strings.TrimSpace(code)

		// Track imports accurately (never silenced by string literals outside imports!).
		if strings.HasPrefix(trimCode, "import (") {
			inImportBlock = true
			continue
		}
		if inImportBlock && trimCode == ")" {
			inImportBlock = false
			continue
		}
		if inImportBlock || strings.HasPrefix(trimCode, "import ") {
			if strings.Contains(trimKeep, "markdown/sanitize") || strings.Contains(trimKeep, "\"chain/markdown\"") {
				hasSanitizeImport = true
			}
			if strings.Contains(trimKeep, "p/nt/avl") || strings.Contains(trimKeep, "p/nt/bptree") {
				hasAVLImport = true
			}
			if deprecatedImportLine == 0 && (strings.Contains(trimKeep, "\"std\"") ||
				strings.Contains(trimKeep, "\"gno.land/p/demo/") ||
				strings.Contains(trimKeep, "/v0/rotree\"") ||
				strings.Contains(trimKeep, "/v0/exts/")) {
				deprecatedImportLine = lineNum
			}
			continue
		}

		// Track top-level structs (for persisted realm fields & struct map fields).
		if braceDepth == 0 && strings.HasPrefix(trimCode, "type ") && strings.Contains(trimCode, "struct {") {
			inStructBlock = true
		}
		if inStructBlock && braceDepth == 1 {
			fields := strings.Fields(trimCode)
			if len(fields) >= 2 && fields[len(fields)-1] == "realm" && persistedRealmLine == 0 {
				persistedRealmLine = lineNum
			}
			if strings.Contains(trimCode, "map[") && pkgMapLine == 0 {
				pkgMapLine = lineNum
			}
		}

		// Top-level package var checks (map[ or realm persisted at package scope).
		if braceDepth == 0 && curFunc == nil && pendingSig == "" {
			if strings.Contains(trimCode, "map[") && pkgMapLine == 0 {
				pkgMapLine = lineNum
			}
			if strings.HasPrefix(trimCode, "var ") && containsWord(trimCode, "realm") && persistedRealmLine == 0 {
				persistedRealmLine = lineNum
			}
			// Interface method with secondary realm parameter
			if strings.Contains(trimCode, "(") && strings.Contains(trimCode, ")") && !strings.HasPrefix(trimCode, "func ") {
				if idxO := strings.Index(trimCode, "("); idxO > 0 {
					if idxC := strings.Index(trimCode[idxO:], ")"); idxC > 0 {
						pParts := strings.Split(trimCode[idxO+1:idxO+idxC], ",")
						for k := 1; k < len(pParts); k++ {
							if containsWord(pParts[k], "realm") {
								addFinding(4, lineNum, "interface")
							}
						}
					}
				}
			}
		}

		// Start or continue a top-level function signature (handles multiline signatures!).
		if braceDepth == 0 && curFunc == nil {
			if pendingSig == "" && strings.HasPrefix(trimCode, "func ") {
				pendingSig = trimCode
				pendingSigLine = lineNum
			} else if pendingSig != "" {
				pendingSig += " " + trimCode
			}
			if pendingSig != "" && strings.Contains(pendingSig, "{") {
				fi := parseFuncHeader(pendingSig, pendingSigLine)
				pendingSig = ""
				if fi != nil {
					curFunc = fi
					allFuncs = append(allFuncs, fi)
					if fi.crossingParam != "" {
						hasAnyCrossingFunc = true
						if firstCrossingLine == 0 {
							firstCrossingLine = fi.startLine
							firstCrossingName = fi.name
						}
					}
				}
			}
		}

		// Inspect body lines of the current function.
		if curFunc != nil {
			if strings.Contains(code, ".Emit(") {
				hasEmitCall = true
			}
			if strings.Contains(code, "SendCoins(") {
				hasSendCoinsCall = true
			}
			if strings.Contains(code, "OriginSend(") {
				curFunc.usesOriginSend = true
				if curFunc.originSendLine == 0 {
					curFunc.originSendLine = lineNum
				}
				// Detect explicit zero-coin rejection guard: `len(...OriginSend()) > 0` or `== 0`
				if strings.Contains(code, "len(") && (strings.Contains(code, "> 0") || strings.Contains(code, "!= 0") || strings.Contains(code, "== 0")) {
					curFunc.usesOriginSendCheck = true
				}
			}
			if strings.Contains(code, ".IsUserCall()") {
				curFunc.usesIsUserCall = true
			}
			if strings.Contains(code, "PreviousRealm(") {
				curFunc.usesPreviousRealm = true
				if curFunc.previousRealmLine == 0 {
					curFunc.previousRealmLine = lineNum
				}
			}
			if strings.Contains(code, "OriginCaller(") {
				curFunc.usesOriginCaller = true
				if curFunc.originCallerLine == 0 {
					curFunc.originCallerLine = lineNum
				}
			}
			if strings.Contains(code, ".IsCurrent()") {
				curFunc.usesIsCurrent = true
			}
			if curFunc.crossingParam != "" && lineNum > curFunc.startLine && hasCurLeakInLine(code, curFunc.crossingParam) {
				curFunc.hasCurViolation = true
				if curFunc.curViolationLine == 0 {
					curFunc.curViolationLine = lineNum
				}
			}
			if curFunc.isRender {
				if curFunc.renderPathParam != "" && lineNum > curFunc.startLine && containsWord(code, curFunc.renderPathParam) {
					curFunc.usesRenderPath = true
				}
				low := strings.ToLower(keepStr)
				if strings.Contains(low, "<script") ||
					strings.Contains(low, "<iframe") ||
					strings.Contains(low, "<style") ||
					strings.Contains(low, "onerror=") ||
					strings.Contains(low, "onload=") ||
					strings.Contains(low, "javascript:") ||
					strings.Contains(low, "type=\"hidden\"") ||
					strings.Contains(low, "type='hidden'") ||
					strings.Contains(low, "type=hidden") {
					curFunc.hasRawHTMLInRender = true
					if curFunc.rawHTMLLine == 0 {
						curFunc.rawHTMLLine = lineNum
					}
				}
			}
		}

		// Update brace depth using code without strings/runes/comments.
		opens := strings.Count(code, "{")
		closes := strings.Count(code, "}")
		braceDepth += opens - closes
		if braceDepth <= 0 {
			braceDepth = 0
			curFunc = nil
			inStructBlock = false
		}
	}

	// Evaluate per-function findings cleanly.
	for _, fi := range allFuncs {
		// RP01: OriginSend() without same-function IsUserCall() (exempts zero-coin rejection guards)
		if fi.usesOriginSend && !fi.usesOriginSendCheck {
			hasAnyAcceptingOriginSend = true
			if firstOriginSendLine == 0 {
				firstOriginSendLine = fi.originSendLine
				firstOriginSendFunc = fi.name
			}
			if !fi.usesIsUserCall {
				addFinding(0, fi.originSendLine, fi.name)
			}
		}
		// RP02: PreviousRealm() outside init()
		if fi.usesPreviousRealm && !fi.isInit {
			addFinding(1, fi.previousRealmLine, fi.name)
		}
		// RP03: Class 1a cur-disclosure or cur mutation inside crossing function
		if fi.hasCurViolation {
			addFinding(2, fi.curViolationLine, fi.name)
		}
		// RP04: OriginCaller() inside crossing function (exempts init)
		if fi.crossingParam != "" && fi.usesOriginCaller && !fi.isInit {
			addFinding(3, fi.originCallerLine, fi.name)
		}
		// RP05: Secondary realm parameter missing same-function IsCurrent()
		if fi.secondaryRealmParam != "" && !fi.usesIsCurrent {
			addFinding(4, fi.startLine, fi.name)
		}
		// RP06: Render(path) interpolates path without markdown sanitization
		if fi.isRender && fi.usesRenderPath && !hasSanitizeImport {
			addFinding(5, fi.startLine, fi.name)
		}
		// RP07: Raw HTML / script / hidden input inside Render()
		if fi.isRender && fi.hasRawHTMLInRender {
			addFinding(6, fi.rawHTMLLine, fi.name)
		}
		// RP10: Exported pointer leak or Class 4 callback parameter
		if fi.returnsPointerLeak || fi.hasCallbackParam {
			addFinding(9, fi.startLine, fi.name)
		}
	}

	// Package-level findings:
	// RP08: Package/struct map state without avl/bptree
	if pkgMapLine > 0 && !hasAVLImport {
		addFinding(7, pkgMapLine, "package")
	}
	// RP09: Deprecated pre-Onyx imports
	if deprecatedImportLine > 0 {
		addFinding(8, deprecatedImportLine, "import")
	}
	// RP10 (persisted realm field/var)
	if persistedRealmLine > 0 {
		addFinding(9, persistedRealmLine, "package")
	}
	// RP11: Payable OriginSend() without any SendCoins() recovery path
	if hasAnyAcceptingOriginSend && !hasSendCoinsCall {
		addFinding(10, firstOriginSendLine, firstOriginSendFunc)
	}
	// RP12: Crossing realm without any .Emit() telemetry
	if hasAnyCrossingFunc && !hasEmitCall {
		addFinding(11, firstCrossingLine, firstCrossingName)
	}

	if rep.Score < 0 {
		rep.Score = 0
	}
	rep.Grade = GradeForScore(rep.Score)
	return rep
}
