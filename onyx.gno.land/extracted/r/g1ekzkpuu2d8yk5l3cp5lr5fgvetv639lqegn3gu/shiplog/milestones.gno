package shiplog

import "chain"

// AddMilestone logs a shipped update for a project and returns the milestone
// ID, which is numbered per project starting at 1. Only the owner or a
// maintainer of an active project can call it.
//
// The title is a single line of at most 80 characters, the summary a single
// line of at most 280, and the link a proof or demo URL starting with
// https:// or http://.
func AddMilestone(cur realm, projectID uint64, title, summary, link string) uint64 {
	caller := cur.Previous().Address()
	ps := mustProject(projectID)
	if !ps.canShip(caller) {
		panic("shiplog: only the project owner or a maintainer can add a milestone")
	}
	ps.assertActive()

	title = cleanLine("milestone title", title, MaxTitleLen)
	summary = cleanLine("milestone summary", summary, MaxSummaryLen)
	link = cleanURL("milestone link", link)

	id := uint64(ps.info.MilestoneCount) + 1
	ts, height := now()
	ps.milestones.Set(idKey(id), &Milestone{
		ID:        id,
		ProjectID: projectID,
		Author:    caller,
		Title:     title,
		Summary:   summary,
		Link:      link,
		Timestamp: ts,
		Height:    height,
	})
	ps.info.MilestoneCount++
	ps.info.LastShipAt = ts
	totalMilestones++
	pushRecentShip(projectID, id)

	chain.Emit("MilestoneAdded",
		"projectID", utoa(projectID),
		"milestoneID", utoa(id),
		"author", caller.String(),
		"title", title,
	)
	return id
}
