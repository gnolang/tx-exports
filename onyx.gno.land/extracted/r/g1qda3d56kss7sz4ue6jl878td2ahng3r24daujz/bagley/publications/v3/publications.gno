package publications

import (
	"gno.land/p/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/terms/v3"
	"time"
)

type consent struct {
	curator  address
	project  string
	summary  string
	deadline int64
	epoch    int64
	revoked  bool
	consumed bool
}
type publication struct {
	project     string
	summary     string
	curator     address
	publishedAt int64
}

var consents = make(map[string]*consent)
var publications = make(map[string]*publication)
var epochs = make(map[address]int64)

func direct(cur realm) address {
	terms.Require(cur.IsCurrent(), "invalid realm frame")
	terms.Require(cur.Previous().IsUserCall(), "direct user call required")
	return cur.Previous().Address()
}
func Epoch(curator address) int64 { return epochs[curator] }
func Authorize(cur realm, digest, project, summary string, deadline, epoch int64) {
	caller := direct(cur)
	terms.Require(len(digest) == 64 && terms.Project(project) && len(summary) > 0 && len(summary) <= 80, "invalid publication terms")
	terms.Require(epoch == epochs[caller], "curator epoch changed")
	terms.Require(deadline > time.Now().UnixMilli() && deadline <= time.Now().UnixMilli()+terms.MaxLifetime, "invalid expiry")
	consents[string(caller)+digest] = &consent{curator: caller, project: project, summary: summary, deadline: deadline, epoch: epoch}
}
func Revoke(cur realm, digest string) {
	caller := direct(cur)
	c := consents[string(caller)+digest]
	terms.Require(c != nil && !c.consumed, "no live publication approval")
	c.revoked = true
}
func InvalidateAll(cur realm) { caller := direct(cur); epochs[caller]++ }
func CanPublish(digest, project, summary string, curator address, deadline, epoch int64) bool {
	c := consents[string(curator)+digest]
	return c != nil && !c.revoked && !c.consumed && c.project == project && c.summary == summary && c.deadline == deadline && c.epoch == epoch && epochs[curator] == epoch && time.Now().UnixMilli() < deadline
}
func Publish(cur realm, digest, project, summary string, curator address, deadline, epoch int64) {
	terms.Require(cur.IsCurrent(), "invalid realm frame")
	terms.Require(cur.Previous().PkgPath() == "gno.land/r/g1qda3d56kss7sz4ue6jl878td2ahng3r24daujz/bagley/coordinator/v3", "only the bound coordinator")
	terms.Require(CanPublish(digest, project, summary, curator, deadline, epoch), "publication not authorized")
	terms.Require(publications[digest] == nil, "already published")
	consents[string(curator)+digest].consumed = true
	publications[digest] = &publication{project: project, summary: summary, curator: curator, publishedAt: time.Now().UnixMilli()}
}
func Exists(digest string) bool { return publications[digest] != nil }
func Render(path string) string {
	return "# Bagley · Collaboration records\n\nA curator-authorized, on-chain publication is created only as part of a successful agreement.\n\n[Protocol](../coordinator/v1)"
}
