package bench

import (
	"strconv"

	"chain"
)

// SetProfile records the caller's public marketplace profile. The address is
// the caller, never an argument. Name is required; bio and skills are optional
// and bounded. Rate is an advertised ask in ugnot, capped at MaxBudget.
func SetProfile(cur realm, name, bio, skills string, rateUgnot int64, available bool) {
	if !cur.IsCurrent() {
		panic(ErrSpoofedRealm)
	}
	ensureInit()

	if len(name) == 0 || len(name) > MaxNameLen || !isValidUTF8(name) {
		panic(ErrInvalidName)
	}
	if len(bio) > MaxBioLen || !isValidUTF8(bio) {
		panic(ErrInvalidBio)
	}
	if len(skills) > MaxSkillsLen || !isValidUTF8(skills) {
		panic(ErrInvalidSkills)
	}
	if rateUgnot < 0 || rateUgnot > MaxBudget {
		panic(ErrInvalidAmount)
	}

	caller := cur.Previous().Address()
	if userProfiles[caller] == nil {
		profileAddresses = append(profileAddresses, caller)
	}
	userProfiles[caller] = &UserProfile{
		Name:          name,
		Bio:           bio,
		Skills:        skills,
		Rate:          rateUgnot,
		Available:     available,
		UpdatedHeight: chainHeight(),
	}

	chain.Emit(
		"ProfileUpdated",
		"address", caller.String(),
		"name", name,
		"available", boolString(available),
		"rate", strconv.FormatInt(rateUgnot, 10),
	)
}
