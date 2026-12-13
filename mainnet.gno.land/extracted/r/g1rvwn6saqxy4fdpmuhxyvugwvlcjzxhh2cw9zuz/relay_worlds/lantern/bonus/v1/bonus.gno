// Package bonus is a world's reference guest room.
// It is published under a separate namespace from the world's rooms.
// It reads the record and registers itself in the directory.
// It does not import the Vault, and the Vault does not know about it.
package bonus

import (
	"strconv"

	"gno.land/p/nt/avl/v0"

	"gno.land/p/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/page/v1"

	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/directory/v1"
	"gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/lantern/record/v1"
)

const (
	// packagePath is this room. scripts/prepare-realms rewrites the publisher.
	// The operator has not confirmed the key that will publish this room.
	packagePath = "gno.land/r/g1rvwn6saqxy4fdpmuhxyvugwvlcjzxhh2cw9zuz/relay_worlds/lantern/bonus/v1"
	hubPath     = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/lantern/hub/v1"
	// lobbyPath is the world's Lobby this page links to. Calls name their Lobby,
	// so a run from a replacement Lobby can still enter.
	lobbyPath = "gno.land/r/g1k2wudgz52w4j5admxsqtsj6ke73h9sz3f6rt7m/relay_worlds/lantern/lobby/v1"
	worldID     = "lantern"               // world:id
	title       = "The keeper's epilogue" // world:guest_title
	epilogue    = "The relay lantern lights the path home. The keeper records your team as the crew that brought the light back." // world:epilogue
)

var entries avl.Tree

// Register lists this room in the directory. The stored path is this package.
// The world must already be registered. A second call keeps the same listing.
func Register(cur realm) {
	if !cur.IsCurrent() {
		panic("A guest room registers itself.")
	}
	directory.RegisterGuestRoom(cross(cur), worldID, title)
}

// Enter unlocks the epilogue for a winning run when a seat enters.
// lobby is the world's Lobby that numbered the run.
func Enter(cur realm, lobby string, runID int64) {
	if !cur.IsCurrent() || !cur.Previous().IsUserCall() {
		panic("Connect a wallet and call the Bonus Room directly.")
	}
	if !record.HasWon(lobby, runID) {
		panic("Open the Vault before entering the Bonus Room.")
	}
	if !record.IsMember(lobby, runID, cur.Previous().Address()) {
		panic("Only a member of this run can enter the Bonus Room.")
	}
	if HasEntered(lobby, runID) {
		return
	}
	entries.Set(entryKey(lobby, runID), true)
}

// HasEntered reports whether a seat unlocked the epilogue for the Lobby's run.
func HasEntered(lobby string, runID int64) bool {
	return entries.Has(entryKey(lobby, runID))
}

// Epilogue is the keeper's text for a run whose seat has entered.
// It is empty until then. The score and the rank stay on the record.
func Epilogue(lobby string, runID int64) string {
	if !HasEntered(lobby, runID) {
		return ""
	}
	return epilogue
}

func entryKey(lobby string, runID int64) string {
	return lobby + " " + strconv.FormatInt(runID, 10)
}

// Render explains the room, or shows one run's door into it.
func Render(path string) string {
	if path == "" {
		return "# " + page.Text(title) + "\n\n" +
			"A guest room. It opens for a pair whose run the world's record marks as won, finished or banked. " +
			"Either player enters once, and the room's closing lines then show on the run's page.\n\n" +
			"This room was published separately from the world's rooms, under its own namespace. It only reads the record.\n\n" +
			"Open your run's door by adding a colon and the run's number to this page's address, or " +
			page.Link("find your run", page.Web(hubPath)) + ".\n"
	}
	runID, err := strconv.ParseInt(path, 10, 64)
	if err != nil || runID <= 0 || strconv.FormatInt(runID, 10) != path {
		return "# " + page.Text(title) + "\n\n" + page.Alert(page.Caution, "Enter a valid run ID.", "Use the run's number, such as "+page.Link(":1", page.At(packagePath, "1"))+".")
	}
	out := page.Trail("Run "+path, page.At(hubPath, path), page.Text(title)) + "# " + page.Text(title) + "\n\n"
	if !record.HasWon(lobbyPath, runID) {
		return out + page.Alert(page.Note, "Awaiting Vault win.", "This room opens once the run's vault is opened on a win.\n\n"+
			page.Button(page.At(hubPath, path), "Back to the run", "outline"))
	}
	if HasEntered(lobbyPath, runID) {
		return out + "> " + page.Text(Epilogue(lobbyPath, runID)) + "\n\n" +
			page.Buttons(page.Button(page.At(hubPath, path), "Back to the run", "outline"))
	}
	return out + page.Alert(page.Success, "Ready to enter.", "The run was won. Either player can enter and unlock the closing lines.\n\n"+
		page.Buttons(
			page.Button(page.Help(packagePath, "Enter", "lobby", lobbyPath, "runID", path), "Enter the room", ""),
			page.Button(page.At(hubPath, path), "Back to the run", "outline"),
		))
}
