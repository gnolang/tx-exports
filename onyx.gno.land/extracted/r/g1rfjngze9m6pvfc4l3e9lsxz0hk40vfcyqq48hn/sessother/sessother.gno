// Package sessother: a realm OUTSIDE the session's allow-paths (spike s1-session).
package sessother

var hits int

func Touch(cur realm) string {
	hits++
	return "touched"
}
