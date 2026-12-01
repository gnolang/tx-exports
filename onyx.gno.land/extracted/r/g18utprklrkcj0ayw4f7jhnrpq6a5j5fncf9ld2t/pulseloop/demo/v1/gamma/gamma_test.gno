package gamma

import (
	"strings"
	"testing"
)

func joined() bool {
	return strings.Contains(Render(""), "**PulseLoop**")
}

func TestJoinedOnDeploy(t *testing.T) {
	if !joined() {
		t.Fatal("init did not join the loop")
	}
}

func TestStrangerCannotLeave(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(address("g1jg8mtutu9khhfwc4nxmuhcpftf0pajdhfvsqf5")))

	r := revive(func() {
		LeaveLoop(cross(cur))
	})
	if r == nil || !joined() {
		t.Fatal("only the owner may leave")
	}
}

func TestOwnerCanLeave(cur realm, t *testing.T) {
	testing.SetRealm(testing.NewUserRealm(owner))
	LeaveLoop(cross(cur))

	if joined() {
		t.Fatal("realm is still in the loop")
	}
}
