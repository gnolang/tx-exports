package xrealm

func CheckCompatibility(consumer Manifest, provider Manifest) Outcome {
	requirements, outcome := prepareConsumer(consumer)
	if !outcome.IsOK() {
		return outcome
	}
	if outcome := provider.Validate(); !outcome.IsOK() {
		return outcome
	}
	if consumer.Realm == provider.Realm {
		return Failed(ErrRealmMismatch, string(consumer.Realm), "consumer and provider must be different realms")
	}
	for _, requirement := range requirements {
		if outcome := CheckRequirement(requirement, provider); !outcome.IsOK() {
			return outcome
		}
	}
	return Passed()
}

func prepareConsumer(consumer Manifest) ([]Requirement, Outcome) {
	if outcome := consumer.Validate(); !outcome.IsOK() {
		return nil, outcome
	}
	if len(consumer.Requires) == 0 {
		return nil, Failed(ErrCapabilityMissing, "requirements", "consumer declares no requirements")
	}
	requirements := append([]Requirement{}, consumer.Requires...)
	for index := 1; index < len(requirements); index++ {
		for cursor := index; cursor > 0 && requirementLess(requirements[cursor], requirements[cursor-1]); cursor-- {
			requirements[cursor], requirements[cursor-1] = requirements[cursor-1], requirements[cursor]
		}
	}
	return requirements, Passed()
}

func requirementLess(left Requirement, right Requirement) bool {
	if left.Name != right.Name {
		return left.Name < right.Name
	}
	if left.Mode != right.Mode {
		return left.Mode < right.Mode
	}
	return left.MinVersion.Compare(right.MinVersion) < 0
}

func CheckRequirement(requirement Requirement, provider Manifest) Outcome {
	if !requirement.Mode.Valid() {
		return Failed(ErrModeUnsupported, string(requirement.Name), "requirement mode must be read or write")
	}
	if !requirement.MinVersion.Valid() {
		return Failed(ErrVersionIncompatible, string(requirement.Name), "requirement minimum version must be non-negative")
	}
	if outcome := provider.Validate(); !outcome.IsOK() {
		return outcome
	}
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

type Match struct {
	Requirement Requirement
	Realm       RealmPath
	Version     Version
}

func CheckAll(consumer Manifest, providers []Manifest) Outcome {
	_, outcome := ResolveAll(consumer, providers)
	return outcome
}

func ResolveAll(consumer Manifest, providers []Manifest) ([]Match, Outcome) {
	requirements, outcome := prepareConsumer(consumer)
	if !outcome.IsOK() {
		return nil, outcome
	}
	if len(providers) == 0 {
		return nil, Failed(ErrNotRegistered, "providers", "at least one provider is required")
	}
	for _, provider := range providers {
		if outcome := provider.Validate(); !outcome.IsOK() {
			return nil, outcome
		}
	}
	if outcome := validateProviderSet(consumer, providers); !outcome.IsOK() {
		return nil, outcome
	}
	matches := []Match{}
	for _, requirement := range requirements {
		match, outcome := matchRequirement(requirement, providers)
		if !outcome.IsOK() {
			return nil, outcome
		}
		matches = append(matches, match)
	}
	return matches, Passed()
}

func validateProviderSet(consumer Manifest, providers []Manifest) Outcome {
	seen := []RealmPath{}
	for _, provider := range providers {
		if outcome := provider.Validate(); !outcome.IsOK() {
			return outcome
		}
		if provider.Realm == consumer.Realm {
			return Failed(ErrRealmMismatch, string(consumer.Realm), "consumer can not satisfy its own requirement")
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

func rejectFailure(outcome Outcome, purpose string) Outcome {
	if outcome.IsOK() {
		return Failed(ErrReceiptInvalid, purpose, "outcome is not a failure")
	}
	if outcome.Failure == nil || !outcome.Failure.Code.Valid() || outcome.Failure.Code == ErrNone {
		return Failed(ErrReceiptInvalid, purpose, "failure is missing or not recognized")
	}
	return outcome
}

func matchRequirement(requirement Requirement, providers []Manifest) (Match, Outcome) {
	var missing Outcome
	var incompatible Outcome
	hasMissing := false
	hasIncompatible := false
	for _, provider := range providers {
		outcome := CheckRequirement(requirement, provider)
		if outcome.IsOK() {
			return Match{Requirement: requirement, Realm: provider.Realm, Version: provider.Version}, outcome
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
		return Match{}, incompatible
	}
	return Match{}, missing
}

func FindCapability(manifest Manifest, name CapabilityID) (Capability, bool) {
	for _, capability := range manifest.Provides {
		if capability.Name == name {
			return capability, true
		}
	}
	return Capability{}, false
}
