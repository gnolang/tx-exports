package rubricdemo

import (
	"chain"
	"chain/runtime"
)

// Projects group a requester's tasks under a title and guidelines. The
// guidelines are public text stored on chain and shown above the rubric on
// every case of the project: put nothing private in them. Anyone can open a
// project (the storage is paid by their transaction); each address can hold
// MaxProjects. A project belongs to its creator and only they can post tasks
// into it.

const (
	MaxProjects       = 20
	maxProjectTitle   = 80
	maxGuidelines     = 1000
	minProjectTitle   = 3
)

type project struct {
	id         uint64
	owner      address
	title      string
	guidelines string
	at         int64
}

var (
	projects    map[uint64]*project
	nextProject uint64
	projectsOf  map[string][]uint64 // owner -> project ids, oldest first
)

func initProjects() {
	projects = map[uint64]*project{}
	nextProject = 0
	projectsOf = map[string][]uint64{}
}

// ProjectInfo is a project as the realm shows it.
type ProjectInfo struct {
	ID         uint64
	Owner      address
	Title      string
	Guidelines string
	At         int64
}

func (p *project) info() ProjectInfo {
	return ProjectInfo{ID: p.id, Owner: p.owner, Title: p.title, Guidelines: p.guidelines, At: p.at}
}

// NewProject creates a project. title is 3 to 80 characters, guidelines up
// to 1,000. Returns the project id.
func NewProject(cur realm, title, guidelines string) uint64 {
	caller := cur.Previous().Address()
	noCoins(cur)
	if len(title) < minProjectTitle || len(title) > maxProjectTitle {
		panic("the title must be 3 to 80 characters")
	}
	if len(guidelines) > maxGuidelines {
		panic("the guidelines must be at most 1000 characters")
	}
	if len(projectsOf[caller.String()]) >= MaxProjects {
		panic("too many projects")
	}
	nextProject++
	projects[nextProject] = &project{id: nextProject, owner: caller, title: title, guidelines: guidelines, at: runtime.ChainHeight()}
	projectsOf[caller.String()] = append(projectsOf[caller.String()], nextProject)
	chain.Emit("NewProject", "project", u64s(nextProject), "owner", caller.String())
	return nextProject
}

// ProjectOf returns a project.
func ProjectOf(id uint64) (ProjectInfo, bool) {
	p := projects[id]
	if p == nil {
		return ProjectInfo{}, false
	}
	return p.info(), true
}

// ProjectsOf lists the projects of an address, oldest first.
func ProjectsOf(who address) []ProjectInfo {
	var out []ProjectInfo
	for _, id := range projectsOf[who.String()] {
		out = append(out, projects[id].info())
	}
	return out
}

func projectTitle(id uint64) string {
	if p := projects[id]; p != nil {
		return p.title
	}
	return ""
}

func projectGuidelines(id uint64) string {
	if p := projects[id]; p != nil {
		return p.guidelines
	}
	return ""
}
