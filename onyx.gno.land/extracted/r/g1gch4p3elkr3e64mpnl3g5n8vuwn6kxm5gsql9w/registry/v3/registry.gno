package registry

import "gno.land/p/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/xrealm/v3"

const realmPath xrealm.RealmPath = "gno.land/r/g1gch4p3elkr3e64mpnl3g5n8vuwn6kxm5gsql9w/registry/v3"

const maxManifests = 256

const maxRealmVersions = 16

const maxReceipts = 256

const maxReceiptsPerComposer = 32

const maxReasonLength = 256

const renderReceipts = 50

var manifests []xrealm.Manifest

var receipts []xrealm.Receipt

var deprecations []xrealm.Deprecation

func Manifest() xrealm.Manifest {
	return xrealm.Manifest{
		Realm:   realmPath,
		Version: xrealm.Version{Major: 1, Minor: 0, Patch: 0},
	}.Seal()
}

func Register(cur realm, manifest xrealm.Manifest) xrealm.Outcome {
	if outcome := registryRequireOrigin(cur, manifest.Realm, "register"); !outcome.IsOK() {
		return outcome
	}
	if outcome := manifest.Validate(); !outcome.IsOK() {
		return outcome
	}
	if !manifest.IsSealed() {
		return xrealm.Failed(xrealm.ErrManifestUnsealed, string(manifest.Realm), "manifest hash does not match its content")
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
		return xrealm.Failed(xrealm.ErrRegistryFull, string(manifest.Realm), "registry manifest limit reached")
	}
	if realmVersionCount(manifest.Realm) >= maxRealmVersions {
		return xrealm.Failed(xrealm.ErrRegistryFull, string(manifest.Realm), "realm version limit reached")
	}
	manifests = append(manifests, sealed.Clone())
	return xrealm.Passed()
}

func Deprecate(cur realm, realmPath string, version xrealm.Version, reason string) xrealm.Outcome {
	target := xrealm.RealmPath(realmPath)
	if outcome := registryRequireOrigin(cur, target, "deprecate"); !outcome.IsOK() {
		return outcome
	}
	if reason == "" {
		return xrealm.Failed(xrealm.ErrManifestInvalid, string(target), "reason must not be empty")
	}
	if len(reason) > maxReasonLength {
		return xrealm.Failed(xrealm.ErrManifestInvalid, string(target), "reason limit reached")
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
	latest, capability, found := findLatestActive(target, capabilityName)
	if !found {
		if hasRealm(target) {
			return xrealm.Manifest{}, xrealm.Capability{}, xrealm.Failed(xrealm.ErrCapabilityMissing, capabilityID, realmPath)
		}
		return xrealm.Manifest{}, xrealm.Capability{}, xrealm.Failed(xrealm.ErrNotRegistered, realmPath, capabilityID)
	}
	return latest, capability, xrealm.Passed()
}

func AppendReceipt(cur realm, receipt xrealm.Receipt) xrealm.Outcome {
	if outcome := registryRequireOrigin(cur, xrealm.RealmPath(receipt.Composer), "append receipt"); !outcome.IsOK() {
		return outcome
	}
	if outcome := receipt.Validate(); !outcome.IsOK() {
		return outcome
	}
	if !receipt.IsSealed() {
		return xrealm.Failed(xrealm.ErrReceiptInvalid, string(receipt.ID), "receipt is not sealed")
	}
	if outcome := validateReceiptSteps(receipt); !outcome.IsOK() {
		return outcome
	}
	if outcome := validateReceiptFreshness(receipt); !outcome.IsOK() {
		return outcome
	}
	for _, existing := range receipts {
		if existing.ID == receipt.ID {
			return xrealm.Passed()
		}
	}
	if composerReceiptCount(receipt.Composer) >= maxReceiptsPerComposer {
		return xrealm.Failed(xrealm.ErrRegistryFull, string(receipt.Composer), "composer receipt limit reached")
	}
	if len(receipts) >= maxReceipts {
		return xrealm.Failed(xrealm.ErrRegistryFull, "receipts", "registry receipt window is full")
	}
	receipts = append(receipts, receipt.Clone())
	return xrealm.Passed()
}

func findVersion(realmPath xrealm.RealmPath, version xrealm.Version) (xrealm.Manifest, bool) {
	for _, manifest := range manifests {
		if manifest.Realm == realmPath && manifest.Version.Compare(version) == 0 {
			return manifest.Clone(), true
		}
	}
	return xrealm.Manifest{}, false
}

func findLatestActive(realmPath xrealm.RealmPath, capabilityID xrealm.CapabilityID) (xrealm.Manifest, xrealm.Capability, bool) {
	latest := xrealm.Manifest{}
	capability := xrealm.Capability{}
	found := false
	for _, manifest := range manifests {
		if manifest.Realm != realmPath {
			continue
		}
		current, ok := xrealm.FindCapability(manifest, capabilityID)
		if !ok {
			continue
		}
		if isDeprecated(realmPath, manifest.Version) {
			continue
		}
		if !found || manifest.Version.Compare(latest.Version) > 0 {
			latest = manifest.Clone()
			capability = current
			found = true
		}
	}
	return latest, capability, found
}

func validateReceiptSteps(receipt xrealm.Receipt) xrealm.Outcome {
	for _, step := range receipt.Steps {
		if step.Status != xrealm.StatusPassed {
			continue
		}
		if _, found := findVersion(step.Provider, step.Version); !found {
			return xrealm.Failed(xrealm.ErrNotRegistered, string(step.Provider), step.Version.String())
		}
	}
	return xrealm.Passed()
}

func validateReceiptFreshness(receipt xrealm.Receipt) xrealm.Outcome {
	for _, step := range receipt.Steps {
		if isDeprecated(step.Provider, step.Version) {
			return xrealm.Failed(xrealm.ErrDeprecated, string(step.Provider), step.Version.String())
		}
	}
	return xrealm.Passed()
}

func registryRequireOrigin(cur realm, expected xrealm.RealmPath, purpose string) xrealm.Outcome {
	if outcome := xrealm.RequireOrigin(purpose, cur, expected); !outcome.IsOK() {
		return outcome
	}
	return xrealm.Passed()
}

func composerReceiptCount(composer xrealm.RealmPath) int {
	count := 0
	for _, receipt := range receipts {
		if receipt.Composer == composer {
			count = count + 1
		}
	}
	return count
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

func hasRealm(realmPath xrealm.RealmPath) bool {
	for _, manifest := range manifests {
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
