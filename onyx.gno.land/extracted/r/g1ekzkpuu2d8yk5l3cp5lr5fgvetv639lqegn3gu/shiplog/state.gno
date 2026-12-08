package shiplog

import (
	"chain/runtime"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/seqid/v0"
)

// projectState is everything the realm stores about one project. It never
// leaves the realm: readers get copies of the exported record types.
type projectState struct {
	info        Project
	milestones  avl.Tree // idKey(milestone ID) -> *Milestone
	reviews     avl.Tree // idKey(review ID) -> Review
	endorsers   avl.Tree // endorseKey(milestone ID, address) -> true
	maintainers avl.Tree // address -> true
}

// shipRef points at one milestone from the home page feed.
type shipRef struct {
	projectID   uint64
	milestoneID uint64
}

// recentShipsMax bounds the home page feed.
const recentShipsMax = 10

var (
	projects        avl.Tree // idKey(project ID) -> *projectState
	projectsByName  avl.Tree // lower-case name -> project ID
	projectsByOwner avl.Tree // ownerKey(owner, project ID) -> project ID
	lastProjectID   seqid.ID

	recentShips []shipRef // oldest first, at most recentShipsMax entries

	totalMilestones   int
	totalReviews      int
	totalEndorsements int

	// realmLink is this realm's gnoweb path, such as "/r/shiplog/shiplog".
	realmLink string
)

func init(cur realm) {
	realmLink = strings.TrimPrefix(cur.PkgPath(), runtime.ChainDomain())
}

// idKey turns an ID into a tree key that sorts in numeric order.
func idKey(id uint64) string {
	return seqid.ID(id).String()
}

// nameKey is the key of the name index: project names are unique when letter
// case is ignored.
func nameKey(name string) string {
	return strings.ToLower(strings.TrimSpace(name))
}

func ownerKey(owner address, projectID uint64) string {
	return owner.String() + ":" + idKey(projectID)
}

func endorseKey(milestoneID uint64, addr address) string {
	return idKey(milestoneID) + ":" + addr.String()
}

// getProject returns the stored project, or nil if there is none.
func getProject(id uint64) *projectState {
	v := projects.Get(idKey(id))
	if v == nil {
		return nil
	}
	return v.(*projectState)
}

func mustProject(id uint64) *projectState {
	ps := getProject(id)
	if ps == nil {
		panic("shiplog: project " + utoa(id) + " not found")
	}
	return ps
}

func (ps *projectState) getMilestone(id uint64) *Milestone {
	v := ps.milestones.Get(idKey(id))
	if v == nil {
		return nil
	}
	return v.(*Milestone)
}

func (ps *projectState) mustMilestone(id uint64) *Milestone {
	m := ps.getMilestone(id)
	if m == nil {
		panic("shiplog: milestone " + utoa(id) + " not found in project " + utoa(ps.info.ID))
	}
	return m
}

func (ps *projectState) isMaintainer(addr address) bool {
	return ps.maintainers.Has(addr.String())
}

// canShip reports whether addr may add milestones: the owner and the
// maintainers can.
func (ps *projectState) canShip(addr address) bool {
	return addr == ps.info.Owner || ps.isMaintainer(addr)
}

func (ps *projectState) assertOwner(caller address) {
	if caller != ps.info.Owner {
		panic("shiplog: only the project owner can do this")
	}
}

func (ps *projectState) assertActive() {
	if !ps.info.Active {
		panic("shiplog: project " + utoa(ps.info.ID) + " is archived")
	}
}

// pushRecentShip records a new milestone in the bounded home page feed.
func pushRecentShip(projectID, milestoneID uint64) {
	start := 0
	if len(recentShips) >= recentShipsMax {
		start = len(recentShips) - recentShipsMax + 1
	}
	next := make([]shipRef, 0, recentShipsMax)
	next = append(next, recentShips[start:]...)
	recentShips = append(next, shipRef{projectID: projectID, milestoneID: milestoneID})
}

func now() (unix int64, height int64) {
	return time.Now().Unix(), runtime.ChainHeight()
}

func itoa(n int) string {
	return strconv.Itoa(n)
}

func utoa(n uint64) string {
	return strconv.FormatUint(n, 10)
}
