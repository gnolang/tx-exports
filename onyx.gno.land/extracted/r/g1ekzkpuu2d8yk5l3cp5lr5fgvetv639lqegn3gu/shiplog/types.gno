package shiplog

// Review tags. A review carries exactly one tag.
const (
	// TagEdgeCase reports a bug, failure mode or untested input.
	TagEdgeCase = "EDGE_CASE"
	// TagUX is feedback on usability, wording or flow.
	TagUX = "UX"
	// TagComposability is feedback on how other realms can build on the project.
	TagComposability = "COMPOSABILITY"
	// TagEndorse vouches for the project or milestone. It is the only tag
	// that raises an endorsement count, and each address can use it once
	// per target.
	TagEndorse = "ENDORSE"
)

// Project is a registered project. Values of this type are snapshots: changing
// one does not change realm state.
type Project struct {
	ID        uint64
	Owner     address
	Name      string
	Summary   string
	RepoURL   string
	DemoURL   string
	CreatedAt int64 // block time of registration, unix seconds
	Height    int64 // block height of registration
	Active    bool  // false once the owner archives the project

	MilestoneCount   int   // also the ID of the latest milestone
	ReviewCount      int   // includes endorsements
	EndorsementCount int   // project-level and milestone-level endorsements
	LastShipAt       int64 // block time of the latest milestone, 0 if none
}

// Milestone is one shipped update of a project.
type Milestone struct {
	ID        uint64 // numbered per project, starting at 1
	ProjectID uint64
	Author    address // the owner or maintainer who logged it
	Title     string
	Summary   string
	Link      string // proof or demo URL
	Timestamp int64  // block time, unix seconds
	Height    int64  // block height

	ReviewCount      int // reviews that target this milestone, endorsements included
	EndorsementCount int
}

// Review is a structured piece of feedback on a project or on one milestone.
type Review struct {
	ID          uint64 // numbered per project, starting at 1
	ProjectID   uint64
	MilestoneID uint64 // 0 when the review is about the project as a whole
	Reviewer    address
	Tag         string // one of the Tag constants
	Comment     string
	Timestamp   int64 // block time, unix seconds
	Height      int64 // block height
}

// IsEndorsement reports whether the review counts as an endorsement.
func (r Review) IsEndorsement() bool {
	return r.Tag == TagEndorse
}
