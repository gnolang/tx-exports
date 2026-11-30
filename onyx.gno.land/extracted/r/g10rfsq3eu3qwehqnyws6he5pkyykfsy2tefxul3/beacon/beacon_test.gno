package beacon

import (
	"strings"
	"testing"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	alice = testutils.TestAddress("alice")
	bob   = testutils.TestAddress("bob")
	carol = testutils.TestAddress("carol")
)

func reset() {
	pages = avl.NewTree()
	userSubs = avl.NewTree()
	feed = nil
}

func TestCreatePage(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "acme", "Acme Swap", "DEX on gno.land", "API, Realm , Website")
	p := mustPage("acme")
	uassert.Equal(t, alice, p.Owner)
	uassert.Equal(t, 3, len(p.Components))
	uassert.Equal(t, "Realm", p.Components[1].Name)
	uassert.Equal(t, Operational, OverallStatus("acme"))
	uassert.True(t, IsOperational("acme"))

	uassert.AbortsWithMessage(t, cur, "beacon: page already exists: acme", func() {
		CreatePage(cross(cur), "acme", "x", "", "")
	})
	uassert.AbortsWithMessage(t, cur, "beacon: slug must be 2-32 chars of a-z, 0-9 or -", func() {
		CreatePage(cross(cur), "Bad Slug", "x", "", "")
	})
	uassert.AbortsWithMessage(t, cur, "beacon: duplicate component API", func() {
		CreatePage(cross(cur), "dup", "x", "", "API,API")
	})
	uassert.AbortsWithMessage(t, cur, "beacon: name is required", func() {
		CreatePage(cross(cur), "noname", "  ", "", "")
	})
}

func TestPermissions(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "acme", "Acme", "", "API")

	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "beacon: "+bob.String()+" is not a maintainer of acme", func() {
		SetStatus(cross(cur), "acme", "API", MajorOutage)
	})
	uassert.AbortsWithMessage(t, cur, "beacon: only the owner can add maintainers", func() {
		AddMaintainer(cross(cur), "acme", bob)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	AddMaintainer(cross(cur), "acme", bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	SetStatus(cross(cur), "acme", "API", Degraded)
	uassert.Equal(t, Degraded, OverallStatus("acme"))
	uassert.AbortsWithMessage(t, cur, "beacon: invalid status broken", func() {
		SetStatus(cross(cur), "acme", "API", "broken")
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	RemoveMaintainer(cross(cur), "acme", bob)
	testing.SetRealm(testing.NewUserRealm(bob))
	uassert.AbortsWithMessage(t, cur, "beacon: "+bob.String()+" is not a maintainer of acme", func() {
		SetStatus(cross(cur), "acme", "API", Operational)
	})

	testing.SetRealm(testing.NewUserRealm(alice))
	TransferOwnership(cross(cur), "acme", carol)
	uassert.AbortsWithMessage(t, cur, "beacon: only the owner can edit the page", func() {
		UpdatePage(cross(cur), "acme", "New", "")
	})
	testing.SetRealm(testing.NewUserRealm(carol))
	UpdatePage(cross(cur), "acme", "Acme v2", "new desc")
	uassert.Equal(t, "Acme v2", mustPage("acme").Name)
}

func TestRealmMaintainer(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "acme", "Acme", "", "Oracle")
	oracle := testing.NewCodeRealm("gno.land/r/acme/oracle")
	AddMaintainer(cross(cur), "acme", oracle.Address())

	testing.SetRealm(oracle)
	SetStatus(cross(cur), "acme", "Oracle", PartialOutage)
	uassert.Equal(t, PartialOutage, ComponentStatus("acme", "Oracle"))
}

func TestIncidentLifecycle(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "acme", "Acme", "", "API, Realm, Website")

	id := OpenIncident(cross(cur), "acme", "API timeouts", MajorOutage, "API, Realm", "Requests are timing out.")
	uassert.Equal(t, 1, id)
	uassert.Equal(t, MajorOutage, ComponentStatus("acme", "API"))
	uassert.Equal(t, MajorOutage, ComponentStatus("acme", "Realm"))
	uassert.Equal(t, Operational, ComponentStatus("acme", "Website"))
	uassert.Equal(t, 1, OpenIncidentCount("acme"))

	// A second, milder incident overlapping on Realm.
	id2 := OpenIncident(cross(cur), "acme", "Slow realm", Degraded, "Realm", "Slower than usual.")
	uassert.Equal(t, 2, id2)

	testing.SkipHeights(720) // one hour
	PostUpdate(cross(cur), "acme", id, Identified, "Bad deploy found.")
	PostUpdate(cross(cur), "acme", id, Resolved, "Rolled back.")

	inc := mustPage("acme").mustIncident(id)
	uassert.False(t, inc.Open())
	uassert.Equal(t, 3, len(inc.Updates))
	// API fully recovered, Realm falls back to the still-open degraded incident.
	uassert.Equal(t, Operational, ComponentStatus("acme", "API"))
	uassert.Equal(t, Degraded, ComponentStatus("acme", "Realm"))
	uassert.Equal(t, Degraded, OverallStatus("acme"))

	uassert.AbortsWithMessage(t, cur, "beacon: incident already resolved", func() {
		PostUpdate(cross(cur), "acme", id, Monitoring, "x")
	})
	uassert.AbortsWithMessage(t, cur, "beacon: unknown incident", func() {
		PostUpdate(cross(cur), "acme", 99, Monitoring, "x")
	})
	uassert.AbortsWithMessage(t, cur, "beacon: phase must be investigating, identified, monitoring or resolved", func() {
		PostUpdate(cross(cur), "acme", id2, "done", "x")
	})
	uassert.AbortsWithMessage(t, cur, "beacon: severity must be maintenance, degraded, partial_outage or major_outage", func() {
		OpenIncident(cross(cur), "acme", "t", Operational, "API", "m")
	})
	uassert.AbortsWithMessage(t, cur, "beacon: unknown component Nope", func() {
		OpenIncident(cross(cur), "acme", "t", Degraded, "Nope", "m")
	})

	PostUpdate(cross(cur), "acme", id2, Resolved, "Back to normal.")
	uassert.True(t, IsOperational("acme"))
	uassert.Equal(t, 5, len(feed))
}

func TestUptime(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "acme", "Acme", "", "API, DB")
	uassert.Equal(t, 10000, ComponentUptime("acme", "API"))

	// 6 hours of major outage on API out of 30 days ≈ 99.17% up.
	id := OpenIncident(cross(cur), "acme", "Down", MajorOutage, "API", "down")
	testing.SkipHeights(6 * 720)
	PostUpdate(cross(cur), "acme", id, Resolved, "up")
	uassert.Equal(t, 9917, ComponentUptime("acme", "API"))

	// 6 hours partial outage on DB counts half.
	id = OpenIncident(cross(cur), "acme", "Partial", PartialOutage, "DB", "partial")
	testing.SkipHeights(6 * 720)
	PostUpdate(cross(cur), "acme", id, Resolved, "up")
	uassert.Equal(t, 9959, ComponentUptime("acme", "DB"))

	// Degraded does not count against uptime.
	id = OpenIncident(cross(cur), "acme", "Slow", Degraded, "DB", "slow")
	testing.SkipHeights(720)
	PostUpdate(cross(cur), "acme", id, Resolved, "ok")
	uassert.Equal(t, 9959, ComponentUptime("acme", "DB"))

	// Outages older than 30 days fall out of the window.
	testing.SkipHeights(31 * 24 * 720)
	uassert.Equal(t, 10000, ComponentUptime("acme", "API"))
}

func TestHeartbeat(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "acme", "Acme", "", "Indexer")
	uassert.AbortsWithMessage(t, cur, "beacon: heartbeat not enabled for Indexer", func() {
		Heartbeat(cross(cur), "acme", "Indexer")
	})
	EnableHeartbeat(cross(cur), "acme", "Indexer", 60)

	testing.SkipHeights(10) // 50s
	uassert.Equal(t, Operational, ComponentStatus("acme", "Indexer"))
	Heartbeat(cross(cur), "acme", "Indexer")

	testing.SkipHeights(20) // 100s without a beat
	uassert.Equal(t, MajorOutage, ComponentStatus("acme", "Indexer"))
	uassert.True(t, strings.Contains(Render("acme"), "(stale)"))

	Heartbeat(cross(cur), "acme", "Indexer")
	uassert.Equal(t, Operational, ComponentStatus("acme", "Indexer"))

	EnableHeartbeat(cross(cur), "acme", "Indexer", 0)
	testing.SkipHeights(1000)
	uassert.Equal(t, Operational, ComponentStatus("acme", "Indexer"))
}

func TestSubscriptions(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "acme", "Acme", "", "API")
	CreatePage(cross(cur), "bolt", "Bolt", "", "API")

	testing.SetRealm(testing.NewUserRealm(bob))
	Subscribe(cross(cur), "acme")
	Subscribe(cross(cur), "bolt")
	uassert.AbortsWithMessage(t, cur, "beacon: already subscribed", func() { Subscribe(cross(cur), "acme") })
	uassert.Equal(t, 1, mustPage("acme").Subscribers.Size())

	out := Render("u/" + bob.String())
	uassert.True(t, strings.Contains(out, "Everything you depend on is operational"))

	testing.SetRealm(testing.NewUserRealm(alice))
	OpenIncident(cross(cur), "bolt", "Down", MajorOutage, "API", "down")
	out = Render("u/" + bob.String())
	uassert.True(t, strings.Contains(out, "1 of 2 projects you follow have issues"))

	testing.SetRealm(testing.NewUserRealm(bob))
	Unsubscribe(cross(cur), "bolt")
	uassert.AbortsWithMessage(t, cur, "beacon: not subscribed", func() { Unsubscribe(cross(cur), "bolt") })
	out = Render("u/" + bob.String())
	uassert.True(t, strings.Contains(out, "Everything you depend on is operational"))
}

func TestComponents(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "acme", "Acme", "", "")
	AddComponent(cross(cur), "acme", "API")
	uassert.AbortsWithMessage(t, cur, "beacon: duplicate component API", func() { AddComponent(cross(cur), "acme", "API") })
	RemoveComponent(cross(cur), "acme", "API")
	uassert.Equal(t, 0, len(mustPage("acme").Components))
}

func TestRender(cur realm, t *testing.T) {
	reset()
	uassert.True(t, strings.Contains(Render(""), "No status pages yet"))

	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "acme", "Acme Swap", "The DEX.", "API, Website")
	CreatePage(cross(cur), "calm", "Calm", "", "API")
	id := OpenIncident(cross(cur), "acme", "API is down", MajorOutage, "API", "Investigating elevated errors.")

	home := Render("")
	uassert.True(t, strings.Contains(home, "Acme Swap"))
	uassert.True(t, strings.Contains(home, "Live activity"))
	// Broken pages are listed before healthy ones.
	uassert.True(t, strings.Index(home, "Acme Swap") < strings.Index(home, "Calm"))

	page := Render("acme")
	uassert.True(t, strings.Contains(page, "Major system outage"))
	uassert.True(t, strings.Contains(page, "Active incidents"))
	uassert.True(t, strings.Contains(page, "🟥"))
	uassert.True(t, strings.Contains(page, "$help&func=Subscribe&slug=acme"))

	testing.SkipHeights(100)
	PostUpdate(cross(cur), "acme", id, Resolved, "Fixed.")
	page = Render("acme")
	uassert.True(t, strings.Contains(page, "All systems operational"))
	uassert.True(t, strings.Contains(page, "Past incidents"))
	uassert.True(t, strings.Contains(page, "lasted 8m"))

	inc := Render("acme/1")
	uassert.True(t, strings.Contains(inc, "Resolved after 8m"))
	uassert.True(t, strings.Contains(inc, "Investigating elevated errors."))

	uassert.True(t, strings.Contains(Render("nope"), "404"))
	uassert.True(t, strings.Contains(Render("acme/9"), "404"))
	uassert.True(t, strings.Contains(Render("help"), "How Beacon works"))
}

func TestRenderSanitizes(cur realm, t *testing.T) {
	reset()
	testing.SetRealm(testing.NewUserRealm(alice))
	CreatePage(cross(cur), "evil", "[click](javascript:alert(1))", "", "API")
	out := Render("")
	uassert.False(t, strings.Contains(out, "](javascript:"))
	uassert.False(t, strings.Contains(Render("<script>"), "<script>"))
}

func TestFormatting(t *testing.T) {
	uassert.Equal(t, "99.05%", pct(9905))
	uassert.Equal(t, "100.00%", pct(10000))
	uassert.Equal(t, "2h 5m", dur(125*60*1000000000))
}
