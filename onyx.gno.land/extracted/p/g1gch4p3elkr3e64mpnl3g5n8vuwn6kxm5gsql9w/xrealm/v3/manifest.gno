package xrealm

import "strings"

const maxProvidedCapabilities = 64

const maxRequiredCapabilities = 64

func (manifest Manifest) Validate() Outcome {
	if !validRealmPath(manifest.Realm) {
		return Failed(ErrManifestInvalid, string(manifest.Realm), "realm path must be a gno.land/r/ path")
	}
	if manifest.Version.IsZero() {
		return Failed(ErrManifestInvalid, string(manifest.Realm), "version must not be zero")
	}
	if manifest.Version.Major < 0 || manifest.Version.Minor < 0 || manifest.Version.Patch < 0 {
		return Failed(ErrManifestInvalid, string(manifest.Realm), "version components must not be negative")
	}
	if len(manifest.Provides) > maxProvidedCapabilities {
		return Failed(ErrManifestInvalid, string(manifest.Realm), "provided capability limit reached")
	}
	if len(manifest.Requires) > maxRequiredCapabilities {
		return Failed(ErrManifestInvalid, string(manifest.Realm), "required capability limit reached")
	}
	if outcome := validateCapabilities(manifest.Provides); !outcome.IsOK() {
		return outcome
	}
	return validateRequirements(manifest.Requires)
}

func (manifest Manifest) Seal() Manifest {
	requireValidManifest(manifest)
	manifest.Hash = hashText(manifest.canonical())
	return manifest
}

func (manifest Manifest) IsSealed() bool {
	if !manifest.Validate().IsOK() {
		return false
	}
	return manifest.Hash != "" && manifest.Hash == hashText(manifest.canonical())
}

func (manifest Manifest) CanonicalHash() Hash {
	requireValidManifest(manifest)
	return hashText(manifest.canonical())
}

func requireValidManifest(manifest Manifest) {
	if outcome := manifest.Validate(); !outcome.IsOK() {
		panic(outcome.Failure)
	}
}

func (manifest Manifest) Clone() Manifest {
	clone := manifest
	clone.Provides = append([]Capability{}, manifest.Provides...)
	clone.Requires = append([]Requirement{}, manifest.Requires...)
	return clone
}

func (manifest Manifest) canonical() string {
	builder := []string{
		"xrealm.manifest.v1",
		encodeField(string(manifest.Realm)),
		manifest.Version.String(),
	}
	for _, capability := range sortedCapabilities(manifest.Provides) {
		builder = append(builder, encodeField(string(capability.Name))+":"+capability.Mode.String())
	}
	for _, requirement := range sortedRequirements(manifest.Requires) {
		builder = append(builder, encodeField(string(requirement.Name))+":"+requirement.Mode.String()+":"+requirement.MinVersion.String())
	}
	return strings.Join(builder, "|")
}

func validRealmPath(path RealmPath) bool {
	value := string(path)
	if !strings.HasPrefix(value, "gno.land/r/") {
		return false
	}
	if strings.Contains(value, ":") || strings.Contains(value, "#") {
		return false
	}
	if len(value) > 160 {
		return false
	}
	for _, character := range value {
		if character >= 'a' && character <= 'z' {
			continue
		}
		if character >= '0' && character <= '9' {
			continue
		}
		if character == '.' || character == '_' || character == '-' || character == '/' {
			continue
		}
		return false
	}
	return validPathSegments(strings.TrimPrefix(value, "gno.land/r/"))
}

func validPathSegments(suffix string) bool {
	if suffix == "" {
		return false
	}
	segments := strings.Split(suffix, "/")
	for _, segment := range segments {
		if segment == "" || segment == "." || segment == ".." {
			return false
		}
	}
	return true
}

func validCapabilityName(name CapabilityID) bool {
	value := string(name)
	if len(value) == 0 || len(value) > 64 {
		return false
	}
	for _, character := range value {
		if character >= 'a' && character <= 'z' {
			continue
		}
		if character >= '0' && character <= '9' {
			continue
		}
		if character == '.' || character == '_' || character == '-' {
			continue
		}
		return false
	}
	return true
}

func validateCapabilities(capabilities []Capability) Outcome {
	seen := []CapabilityID{}
	for _, capability := range capabilities {
		if capability.Name == "" {
			return Failed(ErrManifestInvalid, "capability", "name must not be empty")
		}
		if !validCapabilityName(capability.Name) {
			return Failed(ErrManifestInvalid, string(capability.Name), "name must match [a-z0-9._-], max 64")
		}
		if capability.Mode != ModeRead && capability.Mode != ModeWrite {
			return Failed(ErrManifestInvalid, string(capability.Name), "mode must be read or write")
		}
		if containsCapability(seen, capability.Name) {
			return Failed(ErrManifestInvalid, string(capability.Name), "duplicate capability")
		}
		seen = append(seen, capability.Name)
	}
	return Passed()
}

func validateRequirements(requirements []Requirement) Outcome {
	seen := []CapabilityID{}
	for _, requirement := range requirements {
		if requirement.Name == "" {
			return Failed(ErrManifestInvalid, "requirement", "name must not be empty")
		}
		if !validCapabilityName(requirement.Name) {
			return Failed(ErrManifestInvalid, string(requirement.Name), "name must match [a-z0-9._-], max 64")
		}
		if requirement.Mode != ModeRead && requirement.Mode != ModeWrite {
			return Failed(ErrManifestInvalid, string(requirement.Name), "mode must be read or write")
		}
		if containsCapability(seen, requirement.Name) {
			return Failed(ErrManifestInvalid, string(requirement.Name), "duplicate requirement")
		}
		if requirement.MinVersion.IsZero() {
			return Failed(ErrManifestInvalid, string(requirement.Name), "minimum version must not be zero")
		}
		if requirement.MinVersion.Major < 0 || requirement.MinVersion.Minor < 0 || requirement.MinVersion.Patch < 0 {
			return Failed(ErrManifestInvalid, string(requirement.Name), "minimum version components must not be negative")
		}
		seen = append(seen, requirement.Name)
	}
	return Passed()
}

func containsCapability(values []CapabilityID, target CapabilityID) bool {
	for _, value := range values {
		if value == target {
			return true
		}
	}
	return false
}

func sortedCapabilities(capabilities []Capability) []Capability {
	sorted := append([]Capability{}, capabilities...)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j].Name < sorted[j-1].Name; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	return sorted
}

func sortedRequirements(requirements []Requirement) []Requirement {
	sorted := append([]Requirement{}, requirements...)
	for i := 1; i < len(sorted); i++ {
		for j := i; j > 0 && sorted[j].Name < sorted[j-1].Name; j-- {
			sorted[j], sorted[j-1] = sorted[j-1], sorted[j]
		}
	}
	return sorted
}
