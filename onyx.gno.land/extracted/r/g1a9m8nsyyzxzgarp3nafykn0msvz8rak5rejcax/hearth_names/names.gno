// Package hearth_names resolves a gno.land @username to its address, so the app
// and bot can offer "@bob" as a payee. It is separate from the vault on purpose:
// it only reads gno.land's user registry and holds no state of its own.
package hearth_names

import (
	"strings"

	"gno.land/r/sys/users"
)

// Resolve returns the address registered to `name` (with or without a leading
// "@"), or "" if there is none or the name no longer points to it.
func Resolve(name string) string {
	name = strings.TrimPrefix(strings.ToLower(strings.TrimSpace(name)), "@")
	if name == "" {
		return ""
	}
	data, isCurrent := users.ResolveName(name)
	if data == nil || !isCurrent {
		return ""
	}
	return data.Addr().String()
}

// NameOf returns the current username registered to `addr`, or "".
func NameOf(addr string) string {
	data := users.ResolveAddress(address(addr))
	if data == nil || data.IsDeleted() {
		return ""
	}
	return data.Name()
}
