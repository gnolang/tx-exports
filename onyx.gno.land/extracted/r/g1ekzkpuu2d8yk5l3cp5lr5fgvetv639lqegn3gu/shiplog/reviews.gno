package shiplog

import "chain"

// AddReview records a structured review and returns its ID, which is numbered
// per project starting at 1. Anyone can review an active project.
//
// milestoneID selects the target: 0 reviews the project as a whole, any other
// value reviews that milestone. tag is one of the Tag constants; letter case
// and separators are ignored, so "EdgeCase" and "edge-case" both work. The
// comment may span several lines and holds at most 1000 characters.
//
// A review tagged ENDORSE counts as an endorsement. Each address can endorse
// a given target once, and the owner and maintainers cannot endorse their own
// project.
func AddReview(cur realm, projectID, milestoneID uint64, tag, comment string) uint64 {
	caller := cur.Previous().Address()
	ps := mustProject(projectID)
	ps.assertActive()

	var milestone *Milestone
	if milestoneID != 0 {
		milestone = ps.mustMilestone(milestoneID)
	}
	tag = cleanTag(tag)
	comment = cleanText("comment", comment, MaxCommentLen)

	if tag == TagEndorse {
		if ps.canShip(caller) {
			panic("shiplog: the owner and maintainers cannot endorse their own project")
		}
		key := endorseKey(milestoneID, caller)
		if ps.endorsers.Has(key) {
			if milestone == nil {
				panic("shiplog: you have already endorsed this project")
			}
			panic("shiplog: you have already endorsed this milestone")
		}
		ps.endorsers.Set(key, true)
		ps.info.EndorsementCount++
		if milestone != nil {
			milestone.EndorsementCount++
		}
		totalEndorsements++
	}

	id := uint64(ps.info.ReviewCount) + 1
	ts, height := now()
	// Reviews never change, so the tree holds them by value: one stored
	// object less per review than a pointer would need.
	ps.reviews.Set(idKey(id), Review{
		ID:          id,
		ProjectID:   projectID,
		MilestoneID: milestoneID,
		Reviewer:    caller,
		Tag:         tag,
		Comment:     comment,
		Timestamp:   ts,
		Height:      height,
	})
	ps.info.ReviewCount++
	if milestone != nil {
		milestone.ReviewCount++
	}
	totalReviews++

	chain.Emit("ReviewAdded",
		"projectID", utoa(projectID),
		"milestoneID", utoa(milestoneID),
		"reviewID", utoa(id),
		"reviewer", caller.String(),
		"tag", tag,
	)
	return id
}

// Endorse is AddReview with the ENDORSE tag: it vouches for a project
// (milestoneID 0) or for one of its milestones.
func Endorse(cur realm, projectID, milestoneID uint64, comment string) uint64 {
	return AddReview(cur, projectID, milestoneID, TagEndorse, comment)
}
