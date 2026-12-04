// Package knocker is a Phase 1 spike attacker realm that cross-calls whoami.
package knocker

import "gno.land/r/g16rrpy3jkzf0c52pmxjue93ed7dtcjzlwemdaa3/whoami"

func Knock(cur realm) string {
	return whoami.Hello(cross(cur))
}
