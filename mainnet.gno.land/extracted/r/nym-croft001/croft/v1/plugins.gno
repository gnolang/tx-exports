package croft

import (
	"strconv"
	"strings"

	"gno.land/p/nym-croft001/croftkit/v1"
)

const (
	MaxDescribeBytes     = 120
	MaxKindsPerNamespace = 25
)

// RegisterKind registers a third-party widget kind at tier "community".
//
// Security invariants (Blueprint §6.5 & §8.1 T2, T5, T7):
//   - Caller MUST be a deployed code realm (not a user EOA, not an ephemeral maketx run).
//   - Kind MUST be prefixed with "<callerNamespace>." (prevents spoofing another namespace).
//   - Describe() must be non-empty, printable single-line, and <= 120 bytes.
//   - New kinds always start at TierCommunity (rendered boxed in <gno-foreign> with 1 KB budget).
func RegisterKind(cur realm, w croftkit.Widget) {
	caller := cur.Previous()
	if !caller.IsCode() || caller.IsEphemeral() {
		panic("RegisterKind requires a deployed code realm caller")
	}
	if w == nil {
		panic("widget cannot be nil")
	}

	pkgPath := caller.PkgPath()
	ns, ok := extractRealmNamespace(pkgPath)
	if !ok {
		panic("caller realm path has invalid format: " + pkgPath)
	}
	if ns == "community" {
		panic("namespace 'community' is reserved for no-code community widgets")
	}

	kind := strings.TrimSpace(w.Kind())
	if !croftkit.IsValidKindName(kind) {
		panic("invalid widget kind name: " + kind)
	}
	expectedPrefix := ns + "."
	if !strings.HasPrefix(kind, expectedPrefix) || len(kind) <= len(expectedPrefix) {
		panic("third-party widget kind must start with caller namespace prefix '" + expectedPrefix + "'")
	}
	if kinds.Has(kind) {
		panic("widget kind already registered: " + kind)
	}
	nsCount := 0
	kinds.Iterate(expectedPrefix, expectedPrefix+"\xff", func(k string, _ any) bool {
		if strings.HasPrefix(k, expectedPrefix) {
			nsCount++
		}
		return false
	})
	if nsCount >= MaxKindsPerNamespace {
		panic("namespace has reached max registered widgets (" + strconv.Itoa(MaxKindsPerNamespace) + ")")
	}

	desc := strings.TrimSpace(w.Describe())
	if desc == "" {
		panic("widget description cannot be empty")
	}
	if len(desc) > MaxDescribeBytes {
		panic("widget description exceeds max size of " + strconv.Itoa(MaxDescribeBytes) + " bytes")
	}
	if err := croftkit.CheckPrintableSingleLine(desc); err != nil {
		panic("invalid widget description: " + err.Error())
	}

	allowMultiple := false
	if rw, ok := w.(interface{ AllowMultiple() bool }); ok {
		allowMultiple = rw.AllowMultiple()
	}
	kinds.Set(kind, &KindEntry{
		Kind:          kind,
		Tier:          croftkit.TierCommunity,
		Source:        pkgPath,
		Description:   desc,
		W:             w,
		Disabled:      false,
		AllowMultiple: allowMultiple,
	})
	metrics.ImportsKnown = append(metrics.ImportsKnown, kind)
	recordFunctionCall("RegisterKind")
}

// SetTier promotes or demotes a third-party widget kind between "community" and "verified".
// Only Croft admins may call SetTier. Core widgets cannot be modified.
func SetTier(cur realm, kind, tier string) {
	caller := requireAdmin(cur)
	raw := kinds.Get(strings.TrimSpace(kind))
	if raw == nil {
		panic("widget kind not found: " + kind)
	}
	entry := raw.(*KindEntry)
	if entry.Tier == croftkit.TierCore {
		panic("cannot change tier of a core widget")
	}
	if tier != croftkit.TierVerified && tier != croftkit.TierCommunity {
		panic("third-party widget tier must be 'verified' or 'community'")
	}
	entry.Tier = tier
	recordAction(caller, "SetTier")
}

// Disable toggles the maintainer kill switch for a widget kind (Blueprint §8.1 T6).
// Disabled kinds render as a safe placeholder on any page that includes them.
func Disable(cur realm, kind string, disabled bool) {
	caller := requireAdmin(cur)
	raw := kinds.Get(strings.TrimSpace(kind))
	if raw == nil {
		panic("widget kind not found: " + kind)
	}
	entry := raw.(*KindEntry)
	entry.Disabled = disabled
	recordAction(caller, "Disable")
}

// AddAdmin grants admin privileges to addr.
func AddAdmin(cur realm, addr address) {
	caller := requireAdmin(cur)
	if !addr.IsValid() {
		panic("invalid admin address")
	}
	admins.Set(addr.String(), true)
	teamWallets.Set(addr.String(), true)
	recordAction(caller, "AddAdmin")
}

// AddTeamWallet marks addr as a team/seed wallet so its activity is excluded
// from external retention counters (Blueprint §6.6).
func AddTeamWallet(cur realm, addr address) {
	caller := requireAdmin(cur)
	if !addr.IsValid() {
		panic("invalid team wallet address")
	}
	teamWallets.Set(addr.String(), true)
	recordAction(caller, "AddTeamWallet")
}

// RemoveAdmin revokes admin privileges from addr (cannot remove the last remaining admin).
func RemoveAdmin(cur realm, addr address) {
	caller := requireAdmin(cur)
	if !admins.Has(addr.String()) {
		return
	}
	if admins.Size() <= 1 {
		panic("cannot remove the last remaining admin")
	}
	admins.Remove(addr.String())
	recordAction(caller, "RemoveAdmin")
}

// RemoveTeamWallet removes addr from the excluded team/seed wallet set.
func RemoveTeamWallet(cur realm, addr address) {
	caller := requireAdmin(cur)
	teamWallets.Remove(addr.String())
	recordAction(caller, "RemoveTeamWallet")
}

// --- Helpers ---

func requireAdmin(cur realm) address {
	caller := requireUserCaller(cur)
	if !admins.Has(caller.String()) {
		panic("unauthorized: admin privileges required")
	}
	return caller
}

// extractRealmNamespace extracts "<ns>" from "gno.land/r/<ns>/...".
func extractRealmNamespace(pkgPath string) (string, bool) {
	parts := strings.Split(pkgPath, "/")
	if len(parts) < 4 || parts[1] != "r" || parts[2] == "" {
		return "", false
	}
	return parts[2], true
}
