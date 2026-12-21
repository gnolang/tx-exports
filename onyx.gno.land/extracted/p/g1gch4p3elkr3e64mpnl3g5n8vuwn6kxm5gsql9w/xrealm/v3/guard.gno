package xrealm

func RequireLiveToken(purpose string, rlm realm) Outcome {
	if purpose == "" {
		return Failed(ErrStaleToken, "token", "purpose must not be empty")
	}
	if !rlm.IsCurrent() {
		return Failed(ErrStaleToken, purpose, "realm token is not current")
	}
	return Passed()
}

func RequireOrigin(purpose string, current realm, expected RealmPath) Outcome {
	if purpose == "" {
		return Failed(ErrOriginNotAllowed, "origin", "purpose must not be empty")
	}
	if !validRealmPath(expected) {
		return Failed(ErrOriginNotAllowed, string(expected), "expected origin must be a realm path")
	}
	if !current.IsCurrent() {
		return Failed(ErrStaleToken, purpose, "realm token is not current")
	}
	previous := current.Previous()
	if !previous.IsCode() {
		return Failed(ErrOriginNotAllowed, string(expected), "origin must be a realm")
	}
	if previous.IsEphemeral() {
		return Failed(ErrOriginNotAllowed, string(expected), "ephemeral realms can not compose")
	}
	if previous.PkgPath() != string(expected) {
		return Failed(ErrOriginNotAllowed, string(expected), previous.PkgPath())
	}
	return Passed()
}

func RequireOriginMust(purpose string, current realm, expected RealmPath) {
	if outcome := RequireOrigin(purpose, current, expected); !outcome.IsOK() {
		panic(outcome.Failure)
	}
}

func RequireLiveTokenMust(purpose string, rlm realm) {
	if outcome := RequireLiveToken(purpose, rlm); !outcome.IsOK() {
		panic(outcome.Failure)
	}
}
