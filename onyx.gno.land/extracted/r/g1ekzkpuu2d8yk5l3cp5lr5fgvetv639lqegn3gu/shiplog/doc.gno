// Package shiplog is an on-chain ship log for builders.
//
// A builder registers a project, logs milestones with a proof or demo link,
// and collects structured peer reviews and endorsements. Every record lives
// in this realm's state and is browsable through Render.
//
// # Writing
//
// All state changes go through crossing functions. The caller is always the
// realm or user that made the call, so another realm can own a project and
// ship milestones for itself:
//
//	id := shiplog.RegisterProject(cross(cur), "Tally", "On-chain polls", repo, demo)
//	shiplog.AddMilestone(cross(cur), id, "v0.1", "First deploy", link)
//	shiplog.AddReview(cross(cur), id, 0, shiplog.TagUX, "Clear flow, nice empty state")
//
// # Reading
//
// Read functions are plain (non-crossing) and return copies, never pointers
// into realm state:
//
//	p, ok := shiplog.GetProject(id)
//	n := shiplog.EndorsementCount(id)
//	m, ok := shiplog.LatestMilestone(id)
//
// # Identifiers
//
// Project IDs are global and start at 1. Milestone and review IDs are
// numbered per project and also start at 1. A review with MilestoneID 0 is
// about the project as a whole.
package shiplog
