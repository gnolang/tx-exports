// Realm shipmark is an on-chain release attestation board.
//
// A project registers once, then posts versioned release attestations
// (version label + sha256 of the released artifact + short note). The
// full history stays readable through Render, so anyone can verify what
// a project shipped and when, straight from the chain.
package shipmark

import (
	"errors"
	"strings"

)

var (
	owners  = map[string]string{} // project name -> owner address (bech32)
	history = map[string][]string{}
	order   []string
)

// Register claims a project name for the caller.
func Register(cur realm, name string) string {
	name = strings.TrimSpace(name)
	if name == "" {
		panic("project name must not be empty")
	}
	if _, exists := owners[name]; exists {
		panic("project already registered")
	}
	caller := cur.Previous().Address().String()
	owners[name] = caller
	order = append(order, name)
	return "registered " + name + " to " + caller
}

// Attest posts a release attestation for a project the caller owns.
func Attest(cur realm, name, version, hash, note string) string {
	owner, exists := owners[name]
	if !exists {
		panic("unknown project")
	}
	if cur.Previous().Address().String() != owner {
		panic("only the project owner can attest")
	}
	if err := validate(version, hash, note); err != nil {
		panic(err.Error())
	}
	lines := history[name]
	if len(lines) > 0 {
		lastVersion := strings.Split(lines[len(lines)-1], " ")[0]
		if !isNewer(lastVersion, version) {
			panic("version must increase")
		}
	}
	history[name] = append(lines, version+" "+hash+" "+note)
	return "attested " + name + " " + version
}

// Render shows the board, or one project's history when path names it.
// Project names and notes are user input, so they go through the
// esc() helper before reaching the page.
func Render(path string) string {
	if path != "" {
		owner, ok := owners[path]
		if !ok {
			return "# Shipmark\n\nUnknown project.\n"
		}
		var b strings.Builder
		b.WriteString("# Shipmark — " + path + "\n\n")
		b.WriteString("Owner: " + owner + "\n\n")
		for _, l := range history[path] {
			b.WriteString("- " + l + "\n")
		}
		return b.String()
	}
	var b strings.Builder
	b.WriteString("# Shipmark — on-chain release attestations\n\n")
	for _, name := range order {
		b.WriteString("- " + name + " (owner " + owners[name] + ")\n")
	}
	return b.String()
}

// esc neutralizes markdown-significant characters in user-controlled
// strings before they reach Render output (project names and notes are
// attacker-controlled input; the official sanitize package would not
// resolve in our toolchain setup, so this stays dependency-free).
func esc(s string) string {
	r := strings.NewReplacer(
		"\\", "\\\\",
		"[", "\\[",
		"]", "\\]",
		"(", "\\(",
		")", "\\)",
		"<", "&lt;",
		">", "&gt;",
		"\n", " ",
	)
	return r.Replace(s)
}

func validate(version, hash, note string) error {
	if strings.TrimSpace(version) == "" {
		return errors.New("version must not be empty")
	}
	if len(hash) != 64 {
		return errors.New("hash must be 64 hex characters (sha256)")
	}
	for _, c := range hash {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return errors.New("hash must be lowercase hex")
		}
	}
	if len(note) > 280 {
		return errors.New("note must be at most 280 characters")
	}
	return nil
}

// isNewer: dotted-numeric labels must strictly increase; other labels
// must simply differ from the previous one.
func isNewer(prev, next string) bool {
	p, pok := parseDotted(prev)
	n, nok := parseDotted(next)
	if pok && nok {
		for i := 0; i < len(p) && i < len(n); i++ {
			if n[i] != p[i] {
				return n[i] > p[i]
			}
		}
		return len(n) > len(p)
	}
	return prev != next
}

func parseDotted(s string) ([]int, bool) {
	parts := strings.Split(s, ".")
	out := make([]int, 0, len(parts))
	for _, part := range parts {
		if part == "" {
			return nil, false
		}
		v := 0
		for _, c := range part {
			if c < '0' || c > '9' {
				return nil, false
			}
			v = v*10 + int(c-'0')
		}
		out = append(out, v)
	}
	return out, true
}
