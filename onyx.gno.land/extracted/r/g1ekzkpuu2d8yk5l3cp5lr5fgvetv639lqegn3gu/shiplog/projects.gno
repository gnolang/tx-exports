package shiplog

import "chain"

// MaxMaintainers is the most maintainers one project can have.
const MaxMaintainers = 20

// RegisterProject registers a new project owned by the caller and returns its
// ID. The caller can be a user or another realm.
//
// The name must be unique (letter case ignored), 2 to 40 characters from
// [A-Za-z0-9 ._-], and must not start with "Gno". The summary is a single
// line of at most 280 characters. Both URLs must start with https:// or
// http://.
func RegisterProject(cur realm, name, summary, repoURL, demoURL string) uint64 {
	caller := cur.Previous().Address()

	name = cleanName(name)
	summary = cleanLine("summary", summary, MaxSummaryLen)
	repoURL = cleanURL("repo URL", repoURL)
	demoURL = cleanURL("demo URL", demoURL)

	if projectsByName.Has(nameKey(name)) {
		panic("shiplog: a project with this name is already registered")
	}

	id := uint64(lastProjectID.Next())
	ts, height := now()
	ps := &projectState{
		info: Project{
			ID:        id,
			Owner:     caller,
			Name:      name,
			Summary:   summary,
			RepoURL:   repoURL,
			DemoURL:   demoURL,
			CreatedAt: ts,
			Height:    height,
			Active:    true,
		},
	}
	projects.Set(idKey(id), ps)
	projectsByName.Set(nameKey(name), id)
	projectsByOwner.Set(ownerKey(caller, id), id)

	chain.Emit("ProjectRegistered",
		"projectID", utoa(id),
		"owner", caller.String(),
		"name", name,
	)
	return id
}

// UpdateProject replaces the summary and links of a project. Only the owner
// can call it. The name and the owner cannot be changed.
func UpdateProject(cur realm, projectID uint64, summary, repoURL, demoURL string) {
	caller := cur.Previous().Address()
	ps := mustProject(projectID)
	ps.assertOwner(caller)

	summary = cleanLine("summary", summary, MaxSummaryLen)
	repoURL = cleanURL("repo URL", repoURL)
	demoURL = cleanURL("demo URL", demoURL)

	ps.info.Summary = summary
	ps.info.RepoURL = repoURL
	ps.info.DemoURL = demoURL

	chain.Emit("ProjectUpdated", "projectID", utoa(projectID))
}

// SetProjectActive archives a project (active = false) or reopens it. An
// archived project stays readable but accepts no new milestones or reviews.
// Only the owner can call it.
func SetProjectActive(cur realm, projectID uint64, active bool) {
	caller := cur.Previous().Address()
	ps := mustProject(projectID)
	ps.assertOwner(caller)

	if ps.info.Active == active {
		return
	}
	ps.info.Active = active

	status := "archived"
	if active {
		status = "active"
	}
	chain.Emit("ProjectStatusChanged", "projectID", utoa(projectID), "status", status)
}

// AddMaintainer lets maintainer add milestones to the project. Only the owner
// can call it.
func AddMaintainer(cur realm, projectID uint64, maintainer address) {
	caller := cur.Previous().Address()
	ps := mustProject(projectID)
	ps.assertOwner(caller)

	if !maintainer.IsValid() {
		panic("shiplog: maintainer is not a valid address")
	}
	if maintainer == ps.info.Owner {
		panic("shiplog: the owner is already allowed to ship")
	}
	if ps.isMaintainer(maintainer) {
		panic("shiplog: address is already a maintainer")
	}
	if ps.maintainers.Size() >= MaxMaintainers {
		panic("shiplog: project already has " + itoa(MaxMaintainers) + " maintainers")
	}
	ps.maintainers.Set(maintainer.String(), true)

	chain.Emit("MaintainerAdded", "projectID", utoa(projectID), "maintainer", maintainer.String())
}

// RemoveMaintainer revokes a maintainer. Milestones they already logged
// stay. Only the owner can call it.
func RemoveMaintainer(cur realm, projectID uint64, maintainer address) {
	caller := cur.Previous().Address()
	ps := mustProject(projectID)
	ps.assertOwner(caller)

	if _, removed := ps.maintainers.Remove(maintainer.String()); !removed {
		panic("shiplog: address is not a maintainer")
	}

	chain.Emit("MaintainerRemoved", "projectID", utoa(projectID), "maintainer", maintainer.String())
}
