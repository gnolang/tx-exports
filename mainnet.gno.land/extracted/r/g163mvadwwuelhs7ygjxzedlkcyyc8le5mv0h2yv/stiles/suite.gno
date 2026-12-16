package stiles

import (
	"chain"
	"crypto/sha256"
	"encoding/hex"
	"strconv"

	"gno.land/p/g163mvadwwuelhs7ygjxzedlkcyyc8le5mv0h2yv/stiles/spec"
)

// AddToSuite adds a scenario to the realm's suite and bumps SuiteVersion.
// Only the admin, in a direct call. Returns the new suite version.
func AddToSuite(cur realm, path, text, class string) int {
	r := mustRealm(path)
	mustAdmin(cur, r)
	if !validClass(class) {
		fail(ErrBadClass, "class must be 1-32 of a-z, '-' or '+'")
	}
	canon, _, err := spec.Canonical(text)
	if err != nil {
		fail(ErrScenarioParse, err.Error())
	}
	if len(r.Suite) >= MaxSuite {
		fail(ErrSuiteFull, "")
	}
	hash := ScenarioHash(canon)
	if inSuite(r, hash) {
		fail(ErrInSuite, hash)
	}
	r.Suite = append(r.Suite, SuiteEntry{Hash: hash, Class: class, Text: canon})
	r.SuiteVersion++
	appendRecord(r, KindSuiteAdd, hash, activeVersion(r))
	chain.Emit("SuiteChanged", "path", path, "scenario", hash, "suiteVersion", strconv.Itoa(r.SuiteVersion))
	return r.SuiteVersion
}

// ScenarioHash is hex(sha256(canonical text)).
func ScenarioHash(canonical string) string {
	sum := sha256.Sum256([]byte(canonical))
	return hex.EncodeToString(sum[:])
}

func inSuite(r *Realm, hash string) bool {
	for _, e := range r.Suite {
		if e.Hash == hash {
			return true
		}
	}
	return false
}

func validClass(c string) bool {
	if len(c) == 0 || len(c) > MaxClassLen {
		return false
	}
	for _, ch := range c {
		if !(ch >= 'a' && ch <= 'z') && ch != '-' && ch != '+' {
			return false
		}
	}
	return true
}
