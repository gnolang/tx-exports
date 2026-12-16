// Package shipbot shows how a realm uses Shiplog to publish its own
// releases from code.
//
// At deploy, shipbot registers itself on Shiplog and announces its first
// version. The project belongs to this realm, so nobody else can post to it,
// and every post is marked realm-verified. Afterwards, the deployer can
// announce new versions through Announce, which posts from the realm's code.
package shipbot

import (
	"strconv"

	"gno.land/r/g1akyma4z45flcfxh0ys037qpks5rp99txjgf9n4/shiplog/v2"
)

const slug = "shipbot"

var admin address // the deployer

func init(cur realm) {
	admin = cur.Previous().Address()
	shiplog.Register(cross(cur), slug, "Shipbot",
		"Example realm that posts its own releases to Shiplog from code", "", "tools")
	shiplog.Ship(cross(cur), slug, "v1.0.0", "launch", "Shipbot deployed",
		"This release was posted by the realm's own init(), not by a person.", "")
}

// Announce posts a release from this realm's code. Admin only.
func Announce(cur realm, version, title, notes string) int {
	if cur.Previous().Address() != admin {
		panic("shipbot: only the admin can announce")
	}
	return shiplog.Ship(cross(cur), slug, version, "feature", title, notes, "")
}

// Render shows the latest release, read back from Shiplog.
func Render(_ string) string {
	out := "# 🤖 Shipbot\n\n" +
		"An example realm that publishes its own releases on [Shiplog](/" + shiplogPath() + ":p/" + slug + ").\n\n"
	r, ok := shiplog.LatestRelease(slug)
	if !ok {
		return out + "*No releases yet.*\n"
	}
	pi, _ := shiplog.GetProject(slug)
	return out + "**Latest:** " + r.Version + " (release " + strconv.Itoa(r.N) + " of " + strconv.Itoa(pi.Releases) + ")\n\n" +
		"Posted from realm code: `" + r.RealmPath + "`\n"
}

func shiplogPath() string {
	return "r/g1akyma4z45flcfxh0ys037qpks5rp99txjgf9n4/shiplog/v2"
}
