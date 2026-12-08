package shiplog

// MaxPageSize is the most records a List function returns in one call.
const MaxPageSize = 50

// Stats returns the realm-wide totals.
func Stats() (projectCount, milestoneCount, reviewCount, endorsementCount int) {
	return projects.Size(), totalMilestones, totalReviews, totalEndorsements
}

// ProjectCount returns the number of registered projects. Project IDs run
// from 1 to ProjectCount.
func ProjectCount() int {
	return projects.Size()
}

// GetProject returns a snapshot of the project, and false if it does not
// exist.
func GetProject(projectID uint64) (Project, bool) {
	ps := getProject(projectID)
	if ps == nil {
		return Project{}, false
	}
	return ps.info, true
}

// ProjectIDByName looks a project up by name, ignoring letter case. It
// returns false if no project has that name.
func ProjectIDByName(name string) (uint64, bool) {
	v := projectsByName.Get(nameKey(name))
	if v == nil {
		return 0, false
	}
	return v.(uint64), true
}

// ListProjects returns up to limit projects, newest first, skipping the first
// offset. limit is capped at MaxPageSize.
func ListProjects(offset, limit int) []Project {
	offset, limit = clampPage(offset, limit)
	out := make([]Project, 0, limit)
	projects.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, v.(*projectState).info)
		return false
	})
	return out
}

// ListProjectsByOwner returns up to limit projects owned by owner, oldest
// first, skipping the first offset. limit is capped at MaxPageSize.
func ListProjectsByOwner(owner address, offset, limit int) []Project {
	if !owner.IsValid() {
		return nil
	}
	offset, limit = clampPage(offset, limit)
	out := make([]Project, 0, limit)
	prefix := owner.String() + ":"
	skipped := 0
	// ';' is the byte after ':', so the range covers exactly this owner.
	projectsByOwner.Iterate(prefix, owner.String()+";", func(_ string, v any) bool {
		if skipped < offset {
			skipped++
			return false
		}
		if ps := getProject(v.(uint64)); ps != nil {
			out = append(out, ps.info)
		}
		return len(out) >= limit
	})
	return out
}

// ProjectPath returns the gnoweb path of a project's page, such as
// "/r/shiplog/shiplog:project/1", so that other realms can link to it. It
// does not check that the project exists.
func ProjectPath(projectID uint64) string {
	return projectLink(projectID)
}

// IsActive reports whether the project exists and is not archived.
func IsActive(projectID uint64) bool {
	ps := getProject(projectID)
	return ps != nil && ps.info.Active
}

// MilestoneCount returns how many milestones the project has shipped, or 0
// if the project does not exist.
func MilestoneCount(projectID uint64) int {
	ps := getProject(projectID)
	if ps == nil {
		return 0
	}
	return ps.info.MilestoneCount
}

// ReviewCount returns how many reviews the project has received, endorsements
// included, or 0 if the project does not exist.
func ReviewCount(projectID uint64) int {
	ps := getProject(projectID)
	if ps == nil {
		return 0
	}
	return ps.info.ReviewCount
}

// EndorsementCount returns how many endorsements the project and its
// milestones have received, or 0 if the project does not exist.
func EndorsementCount(projectID uint64) int {
	ps := getProject(projectID)
	if ps == nil {
		return 0
	}
	return ps.info.EndorsementCount
}

// GetMilestone returns a snapshot of one milestone, and false if the project
// or the milestone does not exist.
func GetMilestone(projectID, milestoneID uint64) (Milestone, bool) {
	ps := getProject(projectID)
	if ps == nil {
		return Milestone{}, false
	}
	m := ps.getMilestone(milestoneID)
	if m == nil {
		return Milestone{}, false
	}
	return *m, true
}

// LatestMilestone returns the most recent milestone of a project, and false
// if the project does not exist or has not shipped yet.
func LatestMilestone(projectID uint64) (Milestone, bool) {
	ps := getProject(projectID)
	if ps == nil || ps.info.MilestoneCount == 0 {
		return Milestone{}, false
	}
	return GetMilestone(projectID, uint64(ps.info.MilestoneCount))
}

// ListMilestones returns up to limit milestones of a project, newest first,
// skipping the first offset. limit is capped at MaxPageSize.
func ListMilestones(projectID uint64, offset, limit int) []Milestone {
	ps := getProject(projectID)
	if ps == nil {
		return nil
	}
	offset, limit = clampPage(offset, limit)
	out := make([]Milestone, 0, limit)
	ps.milestones.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, *v.(*Milestone))
		return false
	})
	return out
}

// GetReview returns a snapshot of one review, and false if the project or the
// review does not exist.
func GetReview(projectID, reviewID uint64) (Review, bool) {
	ps := getProject(projectID)
	if ps == nil {
		return Review{}, false
	}
	v := ps.reviews.Get(idKey(reviewID))
	if v == nil {
		return Review{}, false
	}
	return v.(Review), true
}

// ListReviews returns up to limit reviews of a project, newest first,
// skipping the first offset. limit is capped at MaxPageSize.
func ListReviews(projectID uint64, offset, limit int) []Review {
	ps := getProject(projectID)
	if ps == nil {
		return nil
	}
	offset, limit = clampPage(offset, limit)
	out := make([]Review, 0, limit)
	ps.reviews.ReverseIterateByOffset(offset, limit, func(_ string, v any) bool {
		out = append(out, v.(Review))
		return false
	})
	return out
}

// HasEndorsed reports whether addr has endorsed the project (milestoneID 0)
// or the given milestone.
func HasEndorsed(projectID, milestoneID uint64, addr address) bool {
	ps := getProject(projectID)
	return ps != nil && ps.endorsers.Has(endorseKey(milestoneID, addr))
}

// IsMaintainer reports whether addr is a maintainer of the project. The owner
// is not listed as a maintainer; use CanShip to cover both.
func IsMaintainer(projectID uint64, addr address) bool {
	ps := getProject(projectID)
	return ps != nil && ps.isMaintainer(addr)
}

// CanShip reports whether addr may add milestones to the project, as its
// owner or as a maintainer.
func CanShip(projectID uint64, addr address) bool {
	ps := getProject(projectID)
	return ps != nil && ps.canShip(addr)
}

// Maintainers returns the maintainer addresses of a project in sorted order.
func Maintainers(projectID uint64) []address {
	ps := getProject(projectID)
	if ps == nil {
		return nil
	}
	out := make([]address, 0, ps.maintainers.Size())
	ps.maintainers.Iterate("", "", func(key string, _ any) bool {
		out = append(out, address(key))
		return false
	})
	return out
}

// clampPage normalizes paging arguments: a negative offset becomes 0, and a
// limit outside 1..MaxPageSize becomes MaxPageSize.
func clampPage(offset, limit int) (int, int) {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > MaxPageSize {
		limit = MaxPageSize
	}
	return offset, limit
}
