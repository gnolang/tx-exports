package mochi_maze

import (
	"strings"
	"testing"
)

var (
	alice = address("g1juz2yxmdsa6audkp6ep9vfv80c8p5u76e03vvh")
	bob   = address("g125em6arxsnj49vx35f0n0z34putv5ty3376fg5")
)

func reset() {
	runs = map[address]*run{}
	best = map[address]int{}
	players = nil
	finishes = 0
}

func startAs(cur realm, player address) string {
	testing.SetRealm(testing.NewUserRealm(player))
	return Start(cross(cur))
}

func moveAs(cur realm, player address, dir string) string {
	testing.SetRealm(testing.NewUserRealm(player))
	return Move(cross(cur), dir)
}

func TestStartAndWall(cur realm, t *testing.T) {
	reset()
	board := startAs(cur, alice)
	if !strings.Contains(board, "@") || !strings.Contains(board, "steps 0") {
		t.Fatalf("unexpected start board:\n%s", board)
	}
	// Up from the entrance is a hedge wall.
	if rec := revive(func() { moveAs(cur, alice, "up") }); rec == nil {
		t.Fatalf("expected wall move to panic")
	}
	if runs[alice].steps != 0 {
		t.Fatalf("wall bump counted as a step")
	}
	// Unknown directions panic too.
	if rec := revive(func() { moveAs(cur, alice, "sideways") }); rec == nil {
		t.Fatalf("expected unknown direction to panic")
	}
}

func TestMoveBeforeStart(cur realm, t *testing.T) {
	reset()
	if rec := revive(func() { moveAs(cur, alice, "down") }); rec == nil {
		t.Fatalf("expected move before Start to panic")
	}
}

// The optimal route: down x4 (yarn 1), right x5, up x3 (yarn 2),
// down x3, right, down x2 into the exit = 18 steps.
func TestOptimalRouteFinishes(cur realm, t *testing.T) {
	reset()
	startAs(cur, alice)
	route := []string{
		"down", "down", "down", "down",
		"right", "right", "right", "right", "right",
		"up", "up", "up",
		"down", "down", "down",
		"right", "down", "down",
	}
	var board string
	for _, dir := range route {
		board = moveAs(cur, alice, dir)
	}
	if !runs[alice].finished {
		t.Fatalf("route did not finish:\n%s", board)
	}
	if runs[alice].steps != 18 || best[alice] != 18 {
		t.Fatalf("expected 18 steps, got run=%d best=%d", runs[alice].steps, best[alice])
	}
	if runs[alice].yarn != yarnTotal {
		t.Fatalf("expected all yarn collected")
	}
	if !strings.Contains(board, "finished!") {
		t.Fatalf("board should celebrate:\n%s", board)
	}
	// Moving after finishing panics until a fresh Start.
	if rec := revive(func() { moveAs(cur, alice, "left") }); rec == nil {
		t.Fatalf("expected move after finish to panic")
	}
}

func TestExitLockedWithoutYarn(cur realm, t *testing.T) {
	reset()
	startAs(cur, alice)
	// Sneak to the gate with only the first yarn ball:
	// down x4 (yarn), right x6, down, then down into the locked exit.
	for _, dir := range []string{
		"down", "down", "down", "down",
		"right", "right", "right", "right", "right", "right",
		"down",
	} {
		moveAs(cur, alice, dir)
	}
	if runs[alice].yarn != 1 {
		t.Fatalf("expected exactly one yarn, got %d", runs[alice].yarn)
	}
	if rec := revive(func() { moveAs(cur, alice, "down") }); rec == nil {
		t.Fatalf("expected locked exit to panic")
	}
	if runs[alice].finished {
		t.Fatalf("locked exit must not finish the run")
	}
}

func TestLeaderboardAndStatus(cur realm, t *testing.T) {
	reset()
	// Alice finishes optimally (18). Bob takes a detour first (20).
	startAs(cur, alice)
	for _, dir := range []string{
		"down", "down", "down", "down",
		"right", "right", "right", "right", "right",
		"up", "up", "up", "down", "down", "down",
		"right", "down", "down",
	} {
		moveAs(cur, alice, dir)
	}
	startAs(cur, bob)
	for _, dir := range []string{
		"right", "left", // detour
		"down", "down", "down", "down",
		"right", "right", "right", "right", "right",
		"up", "up", "up", "down", "down", "down",
		"right", "down", "down",
	} {
		moveAs(cur, bob, dir)
	}
	leaders := leaderboard()
	if len(leaders) != 2 || leaders[0] != alice || leaders[1] != bob {
		t.Fatalf("unexpected leaderboard: %v", leaders)
	}
	if !strings.Contains(Status(bob), "best 20 steps") {
		t.Fatalf("unexpected status: %s", Status(bob))
	}
	out := Render("")
	if !strings.Contains(out, "Mochi Maze") || !strings.Contains(out, "18 steps") {
		t.Fatalf("render missing title/leaderboard:\n%s", out)
	}
}
