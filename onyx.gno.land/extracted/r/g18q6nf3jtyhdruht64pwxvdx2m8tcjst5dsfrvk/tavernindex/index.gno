package tavernindex

import (
	"strconv"
	"strings"
)

var (
	projects    []*Project
	nameIndex   = map[string]int{}  // lowercased project name -> project id
	recommended = map[string]bool{} // "<id>|<address>" -> already recommended
)

// RegisterProject adds a project to the index and returns its id.
// Names are unique across the whole index (case-insensitive): the field this
// hackathon kept colliding on (TavernBoard was submitted ~10 times) is the
// one field this realm refuses to duplicate.
func RegisterProject(cur realm, name, category, description, link string) int {
	author := cur.Previous().Address()

	name = strings.TrimSpace(name)
	if len(name) == 0 || len(name) > 40 {
		panic("name must be 1-40 characters")
	}
	if _, ok := categoryLabel(category); !ok {
		panic("unknown category: " + category)
	}
	description = strings.TrimSpace(description)
	if len(description) == 0 || len(description) > 140 {
		panic("description must be 1-140 characters")
	}
	if len(link) > 120 ||
		!(strings.HasPrefix(link, "https://") || strings.HasPrefix(link, "http://")) {
		panic("link must be an http(s) URL of at most 120 characters")
	}

	key := strings.ToLower(name)
	if _, taken := nameIndex[key]; taken {
		panic("a project with this name is already registered")
	}

	id := len(projects)
	projects = append(projects, &Project{
		ID:          id,
		Name:        name,
		Category:    category,
		Description: description,
		Link:        link,
		Author:      author,
	})
	nameIndex[key] = id
	return id
}

// Recommend records one recommendation for a project. One per address per
// project; a second call from the same address panics.
func Recommend(cur realm, id int) {
	if id < 0 || id >= len(projects) {
		panic("no project with this id")
	}
	addr := cur.Previous().Address()
	key := strconv.Itoa(id) + "|" + addr.String()
	if recommended[key] {
		panic("you already recommended this project")
	}
	recommended[key] = true
	projects[id].Recommends++
}

func ProjectCount() int {
	return len(projects)
}

func CategoryCount(slug string) int {
	n := 0
	for _, p := range projects {
		if p.Category == slug {
			n++
		}
	}
	return n
}

// ProjectsInCategory returns the category's projects, most recommended first.
func ProjectsInCategory(slug string) []*Project {
	var out []*Project
	for _, p := range projects {
		if p.Category == slug {
			out = append(out, p)
		}
	}
	// Insertion sort by Recommends, descending. Lists stay small; clarity wins.
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].Recommends > out[j-1].Recommends; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	return out
}

// LatestProjects returns the n most recently registered projects, newest first.
func LatestProjects(n int) []*Project {
	var out []*Project
	for i := len(projects) - 1; i >= 0 && len(out) < n; i-- {
		out = append(out, projects[i])
	}
	return out
}
