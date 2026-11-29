package backstage

import "gno.land/r/nym-scottof001/ontab/v0"

// Read views for clients (vm/qeval_json).

type ClubView struct {
	Slug      string
	Title     string
	Bio       string
	Creator   string
	PlanID    uint64
	PlanName  string
	Price     int64 // ugnot per period
	Period    int64 // seconds
	PlanOpen  bool
	Members   int // active OnTab subscribers right now
	Posts     int
	CreatedAt int64
}

type PostView struct {
	Author    string
	Body      string
	At        int64
	ByCreator bool
}

func ClubCount() int { return len(order) }

// ListClubs returns clubs newest first.
func ListClubs(offset, limit int) []ClubView {
	out := []ClubView{}
	if offset < 0 || limit <= 0 {
		return out
	}
	if limit > 50 {
		limit = 50
	}
	for i := len(order) - 1 - offset; i >= 0 && len(out) < limit; i-- {
		out = append(out, mustGet(order[i]).view())
	}
	return out
}

func GetClub(slug string) ClubView { return mustGet(slug).view() }

// Posts returns a page of a club's wall, newest first.
func Posts(slug string, offset, limit int) []PostView {
	c := mustGet(slug)
	out := []PostView{}
	if limit > 50 {
		limit = 50
	}
	for i := offset; i >= 0 && i < len(c.posts) && len(out) < limit; i++ {
		p := c.posts[i]
		out = append(out, PostView{Author: p.author.String(), Body: p.body, At: p.at, ByCreator: p.byCreator})
	}
	return out
}

func (c *club) view() ClubView {
	plan := ontab.GetPlan(c.planID)
	return ClubView{
		Slug:      c.slug,
		Title:     c.title,
		Bio:       c.bio,
		Creator:   c.creator.String(),
		PlanID:    c.planID,
		PlanName:  plan.Name,
		Price:     plan.Price,
		Period:    plan.Period,
		PlanOpen:  plan.Active,
		Members:   ontab.ActiveCount(c.planID),
		Posts:     c.postCount,
		CreatedAt: c.createdAt,
	}
}
