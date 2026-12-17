package xrealm

func CheckCompatibility(consumer Manifest, provider Manifest) Outcome {
	if outcome := consumer.Validate(); !outcome.IsOK() {
		return outcome
	}
	if outcome := provider.Validate(); !outcome.IsOK() {
		return outcome
	}
	if consumer.Realm == provider.Realm {
		return Failed(ErrRealmMismatch, string(consumer.Realm), "consumer and provider must be different realms")
	}
	for _, requirement := range consumer.Requires {
		if outcome := CheckRequirement(requirement, provider); !outcome.IsOK() {
			return outcome
		}
	}
	return Passed()
}

func CheckRequirement(requirement Requirement, provider Manifest) Outcome {
	capability, found := FindCapability(provider, requirement.Name)
	if !found {
		return Failed(ErrCapabilityMissing, string(requirement.Name), string(provider.Realm))
	}
	if !capability.Mode.Covers(requirement.Mode) {
		return Failed(ErrModeUnsupported, string(requirement.Name), string(provider.Realm)+" provides "+capability.Mode.String())
	}
	if !provider.Version.Satisfies(requirement.MinVersion) {
		return Failed(ErrVersionIncompatible, string(requirement.Name), string(provider.Realm)+" is "+provider.Version.String())
	}
	return Passed()
}

func CheckAll(consumer Manifest, providers []Manifest) Outcome {
	if outcome := consumer.Validate(); !outcome.IsOK() {
		return outcome
	}
	if outcome := validateProviderSet(providers); !outcome.IsOK() {
		return outcome
	}
	for _, requirement := range consumer.Requires {
		if outcome := matchRequirement(requirement, providers); !outcome.IsOK() {
			return outcome
		}
	}
	return Passed()
}

func FindCapability(manifest Manifest, name CapabilityID) (Capability, bool) {
	for _, capability := range manifest.Provides {
		if capability.Name == name {
			return capability, true
		}
	}
	return Capability{}, false
}

func validateProviderSet(providers []Manifest) Outcome {
	if len(providers) == 0 {
		return Failed(ErrNotRegistered, "providers", "at least one provider is required")
	}
	seen := []RealmPath{}
	for _, provider := range providers {
		if outcome := provider.Validate(); !outcome.IsOK() {
			return outcome
		}
		for _, known := range seen {
			if known == provider.Realm {
				return Failed(ErrRealmMismatch, string(provider.Realm), "provider listed twice")
			}
		}
		seen = append(seen, provider.Realm)
	}
	return Passed()
}

func matchRequirement(requirement Requirement, providers []Manifest) Outcome {
	var missing Outcome
	var incompatible Outcome
	hasMissing := false
	hasIncompatible := false
	for _, provider := range providers {
		outcome := CheckRequirement(requirement, provider)
		if outcome.IsOK() {
			return outcome
		}
		if outcome.Failure.Code == ErrCapabilityMissing {
			if !hasMissing {
				missing = outcome
				hasMissing = true
			}
			continue
		}
		if !hasIncompatible {
			incompatible = outcome
			hasIncompatible = true
		}
	}
	if hasIncompatible {
		return incompatible
	}
	return missing
}
