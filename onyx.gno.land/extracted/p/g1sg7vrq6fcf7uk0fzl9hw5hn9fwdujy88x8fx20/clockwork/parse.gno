package clockwork

import "strings"

// MaxSpecLen caps each text spec accepted by Parse.
const MaxSpecLen = 1024

// Parse builds a Workflow from two short text specs, so that a workflow can be
// declared from a transaction argument.
//
// statesSpec is a comma-separated list. Each entry is an id, optionally
// followed by "*" to mark it terminal and "=Label" to give it a label. The
// first entry is the initial state:
//
//	proposed=Proposed, accepted, done*=Done, rejected*
//
// transitionsSpec is a semicolon-separated list of "name: from > to @role".
// The role is owner, participant or any; it defaults to participant:
//
//	accept: proposed > accepted; complete: accepted > done @owner
//
// Parsed workflows carry no guards; guards are added from Go code only.
func Parse(id, name, statesSpec, transitionsSpec string) (Workflow, error) {
	if len(statesSpec) > MaxSpecLen || len(transitionsSpec) > MaxSpecLen {
		return Workflow{}, invalid("spec longer than %d bytes", MaxSpecLen)
	}
	var states []State
	for _, entry := range splitTrim(statesSpec, ",") {
		s := State{}
		idPart, label, hasLabel := cut(entry, "=")
		idPart = strings.TrimSpace(idPart)
		if strings.HasSuffix(idPart, "*") {
			s.Terminal = true
			idPart = strings.TrimSpace(strings.TrimSuffix(idPart, "*"))
		}
		s.ID = idPart
		s.Label = idPart
		if hasLabel {
			s.Label = strings.TrimSpace(label)
		}
		states = append(states, s)
	}
	initial := ""
	if len(states) > 0 {
		initial = states[0].ID
	}
	var transitions []Transition
	for _, entry := range splitTrim(transitionsSpec, ";") {
		tname, rest, ok := cut(entry, ":")
		if !ok {
			return Workflow{}, invalid("transition %q: want \"name: from > to\"", entry)
		}
		role := RoleParticipant
		if edge, r, hasRole := cut(rest, "@"); hasRole {
			rest = edge
			role = strings.TrimSpace(r)
		}
		from, to, ok := cut(rest, ">")
		if !ok {
			return Workflow{}, invalid("transition %q: want \"from > to\"", strings.TrimSpace(tname))
		}
		transitions = append(transitions, Transition{
			Name: strings.TrimSpace(tname),
			From: strings.TrimSpace(from),
			To:   strings.TrimSpace(to),
			Role: role,
		})
	}
	return NewWorkflow(id, strings.TrimSpace(name), initial, states, transitions)
}

// splitTrim splits s on sep and drops blank entries.
func splitTrim(s, sep string) []string {
	var out []string
	for _, part := range strings.Split(s, sep) {
		if p := strings.TrimSpace(part); p != "" {
			out = append(out, p)
		}
	}
	return out
}

// cut splits s around the first sep.
func cut(s, sep string) (before, after string, found bool) {
	if i := strings.Index(s, sep); i >= 0 {
		return s[:i], s[i+len(sep):], true
	}
	return s, "", false
}
