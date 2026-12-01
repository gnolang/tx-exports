package shiftcover

import (
	"strconv"
	"strings"
	"testing"
	"time"
)

var alice = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
var bob = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
var carol = address("g1mmauvurr863nsghrpzq2nhsmgejd3cmpg7ry7a")

func later() int64 { return time.Now().Unix() + 3600 }
func mustPanic(t *testing.T, fn func()) {
	if revive(fn) == nil {
		t.Fatal("expected panic")
	}
}

func TestPostAndRender(cur realm, t *testing.T) {
	posts = nil
	nextID = 0
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostShift(cross(cur), "2026-12-02", "night", "need cover", later())
	if id != 1 {
		t.Fatalf("id = %d", id)
	}
	poster, _, date, shift, note, _, status, found := GetPost(id)
	if !found || poster != alice.String() || date != "2026-12-02" || shift != "night" || note != "need cover" || status != "Open" {
		t.Fatal("stored post mismatch")
	}
	if !strings.Contains(Render(""), "[#1](/r/g1mmauvurr863nsghrpzq2nhsmgejd3cmpg7ry7a/shiftcover:post/1)") {
		t.Fatal("post absent from board")
	}
	if !strings.Contains(Render("post/1"), "need cover") {
		t.Fatal("post absent from detail")
	}
}

func TestClaimRules(cur realm, t *testing.T) {
	posts = nil
	nextID = 0
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostShift(cross(cur), "2026-12-02", "night", "", later())
	mustPanic(t, func() { ClaimShift(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimShift(cross(cur), id)
	mustPanic(t, func() { ClaimShift(cross(cur), id) })
	_, claimer, _, _, _, _, status, _ := GetPost(id)
	if claimer != bob.String() || status != "Claimed" {
		t.Fatal("claim not recorded")
	}
}

func TestConfirmOnlyByPoster(cur realm, t *testing.T) {
	posts = nil
	nextID = 0
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostShift(cross(cur), "2026-12-02", "night", "", later())
	testing.SetRealm(testing.NewUserRealm(bob))
	ClaimShift(cross(cur), id)
	mustPanic(t, func() { ConfirmHandover(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfirmHandover(cross(cur), id)
	_, _, _, _, _, _, status, _ := GetPost(id)
	if status != "Done" {
		t.Fatal("handover not done")
	}
}

func TestCancelRules(cur realm, t *testing.T) {
	posts = nil
	nextID = 0
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostShift(cross(cur), "2026-12-02", "night", "", later())
	testing.SetRealm(testing.NewUserRealm(carol))
	mustPanic(t, func() { CancelPost(cross(cur), id) })
	testing.SetRealm(testing.NewUserRealm(alice))
	CancelPost(cross(cur), id)
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, func() { ClaimShift(cross(cur), id) })
	_, _, _, _, _, _, status, _ := GetPost(id)
	if status != "Cancelled" {
		t.Fatal("post not cancelled")
	}
}

func TestExpiryCapsAndSanitization(cur realm, t *testing.T) {
	posts = nil
	nextID = 0
	testing.SetRealm(testing.NewUserRealm(alice))
	mustPanic(t, func() { PostShift(cross(cur), "today", "night", "", time.Now().Unix()-1) })
	mustPanic(t, func() { PostShift(cross(cur), "today", "night", strings.Repeat("x", 141), later()) })
	for i := 0; i < 3; i++ {
		PostShift(cross(cur), "today", "night", "", later())
	}
	mustPanic(t, func() { PostShift(cross(cur), "today", "night", "", later()) })
	testing.SetRealm(testing.NewUserRealm(bob))
	id := PostShift(cross(cur), "today", "[x](javascript:alert(1))", "", later())
	if strings.Contains(Render("post/"+strconv.Itoa(id)), "[x](javascript") {
		t.Fatal("markdown injection")
	}
}

func TestClaimDeadlineAndLateConfirmation(cur realm, t *testing.T) {
	posts = nil
	nextID = 0
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostShift(cross(cur), "2026-12-02", "night", "", later())
	posts[0].expires = time.Now().Unix() - 1
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, func() { ClaimShift(cross(cur), id) })
	posts[0].expires = later()
	ClaimShift(cross(cur), id)
	posts[0].expires = time.Now().Unix() - 1
	testing.SetRealm(testing.NewUserRealm(alice))
	ConfirmHandover(cross(cur), id)
	_, _, _, _, _, _, status, _ := GetPost(id)
	if status != "Done" {
		t.Fatal("confirmed claim not recorded")
	}
}

func TestSlotRecycling(cur realm, t *testing.T) {
	posts = nil
	nextID = maxPosts
	for i := 1; i <= maxPosts; i++ {
		posts = append(posts, post{id: i, poster: alice, status: "Done"})
	}
	testing.SetRealm(testing.NewUserRealm(alice))
	id := PostShift(cross(cur), "2026-12-02", "night", "", later())
	if id != maxPosts+1 || len(posts) != maxPosts {
		t.Fatal("slot not recycled")
	}
	_, _, _, _, _, _, _, oldFound := GetPost(1)
	_, _, _, _, _, _, _, newFound := GetPost(id)
	if oldFound || !newFound {
		t.Fatal("IDs were reused or new post missing")
	}
}

func TestRecyclingBoundaries(cur realm, t *testing.T) {
	posts = nil
	nextID = maxPosts
	for i := 1; i <= maxPosts; i++ {
		posts = append(posts, post{id: i, poster: alice, status: "Claimed", expires: later()})
	}
	testing.SetRealm(testing.NewUserRealm(bob))
	mustPanic(t, func() { PostShift(cross(cur), "today", "night", "", later()) })
	if nextID != maxPosts {
		t.Fatal("failed post burned an ID")
	}
	posts[0].status = "Cancelled"
	id := PostShift(cross(cur), "today", "night", "", later())
	if id != maxPosts+1 {
		t.Fatal("cancelled slot not recycled")
	}
	posts[0].expires = time.Now().Unix() - 60*60*24*31
	id = PostShift(cross(cur), "today", "night", "", later())
	if id != maxPosts+2 {
		t.Fatal("old claimed slot not recycled")
	}
	_, _, _, _, _, _, _, oldFound := GetPost(2)
	if oldFound {
		t.Fatal("recycled ID still found")
	}
}
