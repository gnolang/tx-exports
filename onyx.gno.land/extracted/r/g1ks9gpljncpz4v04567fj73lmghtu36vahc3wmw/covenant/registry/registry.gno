package registry

import (
	"chain"
	"chain/runtime/unsafe"
	"strconv"
	"strings"

	"gno.land/p/g1ks9gpljncpz4v04567fj73lmghtu36vahc3wmw/covenant/types"
)

const Capacity = 8

var admin = unsafe.PreviousRealm().Address()
var records [Capacity]types.StrategyMetadata
var revision int64

func requireAdmin(cur realm) {
	caller := cur.Previous()
	if !cur.IsCurrent() || !caller.IsUserCall() || caller.Address() != admin {
		panic("AUTH_ADMIN")
	}
}

// Invite reserves a bounded record for a particular address-based realm path.
func Invite(cur realm, path string) {
	requireAdmin(cur)
	if len(path) > types.MaxPathLength || !strings.HasPrefix(path, "gno.land/r/") || strings.Contains(path, "#") {
		panic("ERR_STRATEGY_PATH")
	}
	namespace, name, ok := strings.Cut(strings.TrimPrefix(path, "gno.land/r/"), "/")
	owner := address(namespace)
	if !ok || !realmName(name) || !types.ValidAddress(owner) {
		panic("ERR_STRATEGY_PATH")
	}
	if index(path) >= 0 {
		panic("ERR_ALREADY_REGISTERED")
	}
	for i := range records {
		if records[i].Status == "" {
			records[i] = types.StrategyMetadata{
				Reference: types.StrategyReference{Path: path, Identity: chain.PackageAddress(path)},
				Owner:     owner, Status: types.Invited,
			}
			return
		}
	}
	panic(types.Capacity)
}

func realmName(path string) bool {
	for _, segment := range strings.Split(path, "/") {
		if segment == "" || segment[0] < 'a' || segment[0] > 'z' {
			return false
		}
		separator := false
		for _, ch := range segment {
			if ch >= 'a' && ch <= 'z' || ch >= '0' && ch <= '9' {
				separator = false
			} else if (ch == '-' || ch == '_') && !separator {
				separator = true
			} else {
				return false
			}
		}
		if separator {
			return false
		}
	}
	return !strings.HasSuffix(path, "_test")
}

func Register(cur realm, version, label string) {
	caller := cur.Previous()
	i := index(caller.PkgPath())
	if !cur.IsCurrent() || !caller.IsCode() || i < 0 || records[i].Reference.Identity != caller.Address() {
		panic("AUTH_STRATEGY_REALM")
	}
	if records[i].Status != types.Invited {
		panic("ERR_ALREADY_REGISTERED")
	}
	update(i, version, label)
}

func Update(cur realm, path, version, label string) {
	caller := cur.Previous()
	i := index(path)
	if i < 0 || records[i].Status != types.Active {
		panic(types.Unregistered)
	}
	if !cur.IsCurrent() || !caller.IsUserCall() || caller.Address() != records[i].Owner {
		panic("AUTH_REGISTRATION_OWNER")
	}
	update(i, version, label)
}

func update(i int, version, label string) {
	if !metadataText(version, types.MaxVersionLength) || !metadataText(label, types.MaxLabelLength) {
		panic("ERR_METADATA_BOUNDS")
	}
	revision = types.NextRevision(revision)
	m := &records[i]
	m.Reference.RegistrationRevision = revision
	m.Version, m.Label, m.Status = version, label, types.Active
}

// Retire releases a slot. Re-inviting the same path requires a fresh registration
// with a higher global revision. A replacement path always has its own identity.
func Retire(cur realm, path string) {
	requireAdmin(cur)
	i := index(path)
	if i < 0 {
		panic(types.Unregistered)
	}
	records[i] = types.StrategyMetadata{}
}

func Lookup(path string) types.StrategyMetadata {
	i := index(path)
	if i < 0 {
		return types.StrategyMetadata{}
	}
	return records[i]
}

func index(path string) int {
	if path == "" || len(path) > types.MaxPathLength {
		return -1
	}
	for i, record := range records {
		if record.Reference.Path == path {
			return i
		}
	}
	return -1
}

func metadataText(value string, limit int) bool {
	if len(value) == 0 || len(value) > limit {
		return false
	}
	for _, c := range value {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
			c == ' ' || c == '-' || c == '_' || c == '.') {
			return false
		}
	}
	return true
}

func Render(path string) string {
	if path == "" {
		result := "# Covenant strategy registry\n"
		for _, m := range records {
			if m.Status != "" {
				result += "\n- " + describe(m)
			}
		}
		return result
	}
	m := Lookup(path)
	if m.Status == "" {
		return types.Unregistered
	}
	return describe(m)
}

func describe(m types.StrategyMetadata) string {
	return m.Reference.Path + " identity=" + m.Reference.Identity.String() +
		" owner=" + m.Owner.String() + " status=" + m.Status + " version=" + m.Version +
		" revision=" + strconv.FormatInt(m.Reference.RegistrationRevision, 10) + " label=" + m.Label
}
