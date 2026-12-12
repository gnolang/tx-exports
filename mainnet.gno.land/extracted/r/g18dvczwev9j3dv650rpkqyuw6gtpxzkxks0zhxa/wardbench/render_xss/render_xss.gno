// Package render_xss is an intentionally vulnerable WardScan benchmark realm
// demonstrating unsanitized Render(path) Markdown/HTML injection, unbounded
// storage growth, and sensitive panic disclosure. DO NOT USE IN PRODUCTION.
package render_xss

import "strings"

var (
	notes      []string
	adminToken = "demo-internal-token-only"
)

// VULNERABLE (WS-010, WS-011): accepts unbounded string directly into global
// state and leaks internal state in panic message.
func PostNote(cur realm, note string) {
	if note == "" {
		panic("empty note rejected by secret token: " + adminToken)
	}
	notes = append(notes, note)
}

// VULNERABLE (WS-007): directly concatenates untrusted path and user-submitted
// notes into Markdown output with zero sanitization.
func Render(path string) string {
	var b strings.Builder
	b.WriteString("# WardBench: render_xss\n\n")
	b.WriteString("Current query path: " + path + "\n\n")
	b.WriteString("## Unsanitized Guestbook\n\n")
	for _, n := range notes {
		b.WriteString("- " + n + "\n")
	}
	b.WriteString("\nExpected WardScan rules: `WS-007`, `WS-010`, `WS-011`\n")
	return b.String()
}
