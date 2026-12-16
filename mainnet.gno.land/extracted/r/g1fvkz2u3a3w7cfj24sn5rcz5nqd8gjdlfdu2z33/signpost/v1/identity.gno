package signpost

import (
	"gno.land/r/demo/profile"
	"gno.land/r/sys/users"
)

// This file connects Signpost to identity that already exists on gno.land:
// the username registry (r/sys/users) and the shared profile fields
// (r/demo/profile). Signpost only reads them; it never writes for a user.

// registeredName returns the gno.land username of addr, or "" if it has none.
func registeredName(addr address) string {
	u := users.ResolveAddress(addr)
	if u == nil || u.IsDeleted() {
		return ""
	}
	return u.Name()
}

// checkHandleOwner refuses a handle that is, or looks like, a gno.land
// username belonging to someone else, so "@leon" on Signpost can only be
// Leon. The check uses the registry's own look-alike rules (l and 1 count
// as i, 0 as o, separators are ignored).
func checkHandleOwner(handle string, caller address) string {
	existing, taken := users.IsCanonicalTaken(handle)
	if !taken {
		return ""
	}
	u, _ := users.ResolveName(existing)
	if u != nil && u.Addr() == caller {
		return ""
	}
	return "handle \"" + handle + "\" matches the gno.land username @" + existing + ", which belongs to someone else"
}

// profileDefaults returns the display name and bio addr already set in
// r/demo/profile, so a new page starts with them instead of blank fields.
func profileDefaults(addr address) (name, bio string) {
	return profile.GetStringField(addr, profile.DisplayName, ""),
		profile.GetStringField(addr, profile.Bio, "")
}
