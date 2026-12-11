// Package backstage is a creator-membership demo built on OnTab.
//
// A creator opens a club tied to one of their OnTab plans. Anyone can read a
// club's wall, but only the creator and members with an active OnTab
// subscription can post on it. The membership check is a single call into
// the OnTab realm, which is the point of the demo: any realm can gate actions
// on a subscription without handling payments itself.
package backstage

import (
	"chain"
	"strconv"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/r/nym-scottof001/ontab/v0"
)

const (
	MaxTitleLen = 64
	MaxBioLen   = 280
	MaxPostLen  = 280
	wallSize    = 100 // newest posts kept per club
)

type post struct {
	author    address
	body      string
	at        int64 // unix seconds
	byCreator bool
}

type club struct {
	slug      string
	title     string
	bio       string
	creator   address
	planID    uint64
	createdAt int64

	posts     []post // newest first, at most wallSize
	postCount int
}

var (
	clubs avl.Tree // slug -> *club
	order []string // slugs in creation order
)

// CreateClub opens a club whose membership is the OnTab plan planID. Only the
// plan's merchant can open a club for it.
func CreateClub(cur realm, slug, title, bio string, planID uint64) {
	if !validSlug(slug) {
		panic("backstage: slug must be 3-32 characters of a-z, 0-9 or -")
	}
	if clubs.Has(slug) {
		panic("backstage: slug already taken")
	}
	if !validText(title, MaxTitleLen) {
		panic("backstage: title must be 1-64 characters")
	}
	if bio != "" && !validText(bio, MaxBioLen) {
		panic("backstage: bio must be at most 280 characters")
	}
	creator := cur.Previous().Address()
	plan := ontab.GetPlan(planID) // panics on unknown plans
	if plan.Merchant != creator.String() {
		panic("backstage: you can only open a club for your own OnTab plan")
	}

	clubs.Set(slug, &club{
		slug:      slug,
		title:     title,
		bio:       bio,
		creator:   creator,
		planID:    planID,
		createdAt: time.Now().Unix(),
	})
	order = append(order, slug)
	chain.Emit("ClubCreated", "slug", slug, "creator", creator.String(), "plan", strconv.FormatUint(planID, 10))
}

// UpdateClub changes a club's title and bio. Only its creator can call it;
// the slug and the membership plan never change.
func UpdateClub(cur realm, slug, title, bio string) {
	c := mustGet(slug)
	if cur.Previous().Address() != c.creator {
		panic("backstage: only the creator can edit this club")
	}
	if !validText(title, MaxTitleLen) {
		panic("backstage: title must be 1-64 characters")
	}
	if bio != "" && !validText(bio, MaxBioLen) {
		panic("backstage: bio must be at most 280 characters")
	}
	c.title = title
	c.bio = bio
	chain.Emit("ClubUpdated", "slug", slug)
}

// Post adds a message to a club's wall. Only the creator and active members
// of the club's OnTab plan can post.
func Post(cur realm, slug, body string) {
	c := mustGet(slug)
	if !validText(body, MaxPostLen) {
		panic("backstage: post must be 1-280 characters")
	}
	author := cur.Previous().Address()
	byCreator := author == c.creator
	if !byCreator && !ontab.IsActive(c.planID, author) {
		panic("backstage: members only, subscribe to plan " + strconv.FormatUint(c.planID, 10) + " on OnTab")
	}

	c.posts = append([]post{{author: author, body: body, at: time.Now().Unix(), byCreator: byCreator}}, c.posts...)
	if len(c.posts) > wallSize {
		c.posts = c.posts[:wallSize]
	}
	c.postCount++
	chain.Emit("Posted", "slug", slug, "author", author.String())
}

// CanPost reports whether addr can post in the club right now.
func CanPost(slug string, addr address) bool {
	c := get(slug)
	if c == nil {
		return false
	}
	return addr == c.creator || ontab.IsActive(c.planID, addr)
}

func get(slug string) *club {
	v := clubs.Get(slug)
	if v == nil {
		return nil
	}
	return v.(*club)
}

func mustGet(slug string) *club {
	c := get(slug)
	if c == nil {
		panic("backstage: unknown club " + slug)
	}
	return c
}

func validSlug(s string) bool {
	if len(s) < 3 || len(s) > 32 {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z') && !(c >= '0' && c <= '9') && c != '-' {
			return false
		}
	}
	return true
}

func validText(s string, max int) bool {
	if s == "" || len(s) > max {
		return false
	}
	for _, c := range s {
		if c < 0x20 && c != '\n' || c == 0x7f {
			return false
		}
	}
	return true
}
