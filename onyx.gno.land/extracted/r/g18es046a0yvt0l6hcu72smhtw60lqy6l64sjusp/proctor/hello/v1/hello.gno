// Package hello is the Phase 0 gate realm (PRD §14). It does one thing: record who called
// it and whether that caller signed with a session key, so scripts/chain/e2e.ts can prove, from
// chain state alone, that a session-signed call really ran as a session.
//
// The path on chain is gno.land/r/<deployer address>/proctor/hello/v1. In the repo it uses
// the placeholder namespace "g18es046a0yvt0l6hcu72smhtw60lqy6l64sjusp", which scripts/chain/deploy.ts rewrites at deploy time.
package hello

import (
	"chain/runtime"
	"strconv"
)

var (
	hits           int
	lastCaller     address
	lastSessionKey address
	lastWasSession bool
)

// Hit records the caller. It is a crossing function, so it can be reached with MsgCall by
// a master key or by a session key whose allow-paths cover this realm.
func Hit(cur realm) int {
	hits++
	// For a session, the previous realm is the MASTER address (PRD §10.2).
	lastCaller = cur.Previous().Address()

	sessionKey, _, _, isSession := runtime.GetSessionInfo()
	lastWasSession = isSession
	if isSession {
		lastSessionKey = sessionKey
	} else {
		lastSessionKey = address("")
	}
	return hits
}

// Status is read through vm/qeval, for example:
//
//	gnokey query vm/qeval -data 'gno.land/r/<addr>/proctor/hello/v1.Status()'
func Status() string {
	return "hits=" + strconv.Itoa(hits) +
		" caller=" + lastCaller.String() +
		" session=" + strconv.FormatBool(lastWasSession) +
		" sessionkey=" + lastSessionKey.String()
}

// Render is the gnoweb page for this realm.
func Render(_ string) string {
	return "# Proctor Phase 0\n\n" +
		"Gate realm for session-key tests on Onyx.\n\n" +
		"`" + Status() + "`\n"
}
