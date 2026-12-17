package registry

import "gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm/v2"

const maxManifests = 256

const maxRealmVersions = 16

const maxReceipts = 256

const renderReceipts = 50

var manifests []xrealm.Manifest

var receipts []xrealm.Receipt

var deprecations []xrealm.Deprecation

func Manifest() xrealm.Manifest {
	return xrealm.Manifest{
		Realm:   "gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/registry/v2",
		Version: xrealm.Version{Major: 1, Minor: 0, Patch: 0},
	}.Seal()
}

func Register(cur realm, manifest xrealm.Manifest) xrealm.Outcome {
	caller := cur.Previous()
	if !caller.IsCode() {
		return xrealm.Failed(xrealm.ErrOriginNotAllowed, string(manifest.Realm), "caller must be a realm")
	}
	if caller.PkgPath() != string(manifest.Realm) {
		return xrealm.Failed(xrealm.ErrOriginNotAllowed, string(manifest.Realm), caller.PkgPath())
	}
	if outcome := manifest.Validate(); !outcome.IsOK() {
		return outcome
	}
	if len(manifest.Provides) == 0 {
		return xrealm.Failed(xrealm.ErrManifestInvalid, string(manifest.Realm), "provider must expose at least one capability")
	}
	sealed := manifest.Seal()
	existing, found := findVersion(sealed.Realm, sealed.Version)
	if found {
		if existing.Hash == sealed.Hash {
			return xrealm.Passed()
		}
		return xrealm.Failed(xrealm.ErrDuplicateVersion, string(sealed.Realm), sealed.Version.String())
	}
	if len(manifests) >= maxManifests {
		return xrealm.Failed(xrealm.ErrManifestInvalid, string(manifest.Realm), "registry manifest limit reached")
	}
	if realmVersionCount(manifest.Realm) >= maxRealmVersions {
		return xrealm.Failed(xrealm.ErrManifestInvalid, string(manifest.Realm), "realm version limit reached")
	}
	manifests = append(manifests, sealed.Clone())
	return xrealm.Passed()
}

func Deprecate(cur realm, realmPath string, version xrealm.Version, reason string) xrealm.Outcome {
	target := xrealm.RealmPath(realmPath)
	caller := cur.Previous()
	if !caller.IsCode() || caller.PkgPath() != string(target) {
		return xrealm.Failed(xrealm.ErrOriginNotAllowed, string(target), "only the provider realm can deprecate its version")
	}
	if reason == "" {
		return xrealm.Failed(xrealm.ErrManifestInvalid, string(target), "reason must not be empty")
	}
	if _, found := findVersion(target, version); !found {
		return xrealm.Failed(xrealm.ErrNotRegistered, string(target), version.String())
	}
	if isDeprecated(target, version) {
		return xrealm.Passed()
	}
	deprecations = append(deprecations, xrealm.Deprecation{Realm: target, Version: version, Reason: reason})
	return xrealm.Passed()
}

func Resolve(cur realm, realmPath string, capabilityID string) (xrealm.Manifest, xrealm.Capability, xrealm.Outcome) {
	target := xrealm.RealmPath(realmPath)
	capabilityName := xrealm.CapabilityID(capabilityID)
	latest := xrealm.Manifest{}
	found := false
	for _, manifest := range manifests {
		if manifest.Realm != target {
			continue
		}
		if _, ok := xrealm.FindCapability(manifest, capabilityName); !ok {
			continue
		}
		if !found || manifest.Version.Compare(latest.Version) > 0 {
			latest = manifest.Clone()
			found = true
		}
	}
	if !found {
		if hasRealm(target) {
			return xrealm.Manifest{}, xrealm.Capability{}, xrealm.Failed(xrealm.ErrCapabilityMissing, capabilityID, realmPath)
		}
		return xrealm.Manifest{}, xrealm.Capability{}, xrealm.Failed(xrealm.ErrNotRegistered, realmPath, capabilityID)
	}
	if isDeprecated(latest.Realm, latest.Version) {
		return xrealm.Manifest{}, xrealm.Capability{}, xrealm.Failed(xrealm.ErrDeprecated, realmPath, latest.Version.String())
	}
	capability, _ := xrealm.FindCapability(latest, capabilityName)
	return latest, capability, xrealm.Passed()
}

func AppendReceipt(cur realm, receipt xrealm.Receipt) xrealm.Outcome {
	caller := cur.Previous()
	if !caller.IsCode() || caller.PkgPath() != string(receipt.Composer) {
		return xrealm.Failed(xrealm.ErrReceiptUnauthorized, string(receipt.Composer), "only the composer can append its receipt")
	}
	if outcome := receipt.Validate(); !outcome.IsOK() {
		return outcome
	}
	if !receipt.IsSealed() {
		return xrealm.Failed(xrealm.ErrReceiptInvalid, string(receipt.ID), "receipt is not sealed")
	}
	for _, existing := range receipts {
		if existing.ID == receipt.ID {
			return xrealm.Passed()
		}
	}
	if len(receipts) >= maxReceipts {
		receipts = receipts[len(receipts)-maxReceipts+1:]
	}
	receipts = append(receipts, receipt.Clone())
	return xrealm.Passed()
}

func findVersion(realmPath xrealm.RealmPath, version xrealm.Version) (xrealm.Manifest, bool) {
	for _, manifest := range manifests {
		if manifest.Realm == realmPath && manifest.Version.Compare(version) == 0 {
			return manifest, true
		}
	}
	return xrealm.Manifest{}, false
}

func realmVersionCount(realmPath xrealm.RealmPath) int {
	count := 0
	for _, manifest := range manifests {
		if manifest.Realm == realmPath {
			count = count + 1
		}
	}
	return count
}

func hasRealm(realmPath xrealm.RealmPath) bool {	for _, manifest := range manifests {
		if manifest.Realm == realmPath {
			return true
		}
	}
	return false
}

func isDeprecated(realmPath xrealm.RealmPath, version xrealm.Version) bool {
	for _, entry := range deprecations {
		if entry.Realm == realmPath && entry.Version.Compare(version) == 0 {
			return true
		}
	}
	return false
}
