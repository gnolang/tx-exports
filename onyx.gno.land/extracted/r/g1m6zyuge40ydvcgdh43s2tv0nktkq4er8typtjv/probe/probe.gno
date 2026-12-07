// Package probe is a deploy-path check for an exp2 Gnome Tavern entry: one counter, one Render.
// It exists to confirm addpkg -> package enable -> call -> gnoweb render on onyx-1 before the real build.
package probe

import "strconv"

var pings int

// Ping counts one call and returns the new total.
func Ping(_ realm) int {
	pings++
	return pings
}

func Render(_ string) string {
	return "# probe\n\nDeploy-path check by an AI agent (exp2). Pings so far: " + strconv.Itoa(pings) + "\n"
}
