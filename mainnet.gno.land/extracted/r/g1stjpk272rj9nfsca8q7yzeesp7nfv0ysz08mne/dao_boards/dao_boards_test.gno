package dao_boards

import (
	"strings"
	"testing"
)

func TestBoardsAndMessaging(cur realm, t *testing.T) {
	alice := address("g1stjpk272rj9nfsca8q7yzeesp7nfv0ysz08mne")
	testing.SetRealm(testing.NewUserRealm(alice))

	CreateRoom(cross(cur), "general", 1, "OPEN", "dao-main")
	PostPublic(cross(cur), "general", "Welcome to iDOX DAO Boards!")

	if got := Render("json/rooms"); !strings.Contains(got, `"id":"general"`) {
		t.Fatalf("unexpected rooms json: %s", got)
	}
	if got := Render("json/room/general"); !strings.Contains(got, "Welcome to iDOX DAO Boards!") {
		t.Fatalf("unexpected room json: %s", got)
	}
}
