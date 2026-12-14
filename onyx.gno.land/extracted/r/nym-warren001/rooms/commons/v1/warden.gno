package commons

import "gno.land/p/nym-warren001/templates/v1"

// warden is the commons' guide, a templates.Dialogue: "talk to warden" opens
// the first node, "choose 2" picks an option. The template keeps each
// player's place in the conversation in one flag of theirs (talk-warden),
// gives no items and sets no other flags, so talking costs a player at most
// that one flag.
//
// Why a function and not a package variable: a variable is stored in the
// realm as some hundred objects (every node, option list and option), and
// the chain loads them one by one, at ~59k gas each, on every talk. A
// function body is code. Measured on gnodev, building the Dialogue here
// makes talk and choose ~2.0-2.7M gas cheaper (about 16M instead of 18M)
// and every other command in the room ~0.1M dearer.
//
// Shape. Every node offers a way on, a way back and a way out, so nobody is
// ever stuck in a conversation. A node shows its text, up to five options
// and "(choose ...)", which must fit in the eight lines of a reply
// (templates.MaxOptions); every line is at most 280 bytes (the test walks
// every node and checks both).
//
// The Star Chart hints are graduated: each step of the quest has a nudge,
// and "I am still stuck" under it gives the plain instructions. They name
// the rooms, the items and the verbs the quest is built from (answer, read
// atlas, pull lever, assemble lens, dial <code> on telescope), not the
// rooms' exact wording, so they stay true when those rooms are polished.
func warden() templates.Dialogue {
	unstuck := []templates.Option{ // under each plain hint
		{Key: "1", Text: "Back to the Star Chart.", Next: "chart"},
		{Key: "2", Text: "Thank you."},
	}
	return templates.Dialogue{NPC: "the Warden", Nodes: []templates.Node{
		{ID: "hello", Text: `The Warden looks up from a ledger thick with names. "Welcome to the Warren! This is the commons, ` +
			`where every traveller first arrives. South is the Threshold, the crossroads, and past it the Star Chart waits. ` +
			`Ask me anything."`, Options: []templates.Option{
			{Key: "1", Text: "How do I get around?", Next: "around"},
			{Key: "2", Text: "Tell me about the Star Chart.", Next: "chart"},
			{Key: "3", Text: "How do I build a room of my own?", Next: "build"},
			{Key: "4", Text: "Is it safe to walk into strangers' rooms?", Next: "safe"},
			{Key: "5", Text: "Goodbye."},
		}},

		// Getting around.
		{ID: "around", Text: `"Walk with n, s, e and w, and u and d for stairs and ladders. Type look to see where you are, ` +
			`examine to see a thing up close, and i for what you carry. Start a line with ' to speak ('hello). ` +
			`home brings you back here from anywhere, and help lists the rest."`, Options: []templates.Option{
			{Key: "1", Text: "What about things I find?", Next: "items"},
			{Key: "2", Text: "Something else.", Next: "hello"},
			{Key: "3", Text: "Thank you."},
		}},
		{ID: "items", Text: `"Rooms hand you things: a feather, a lens, a key. Each one carries the mark of the room that made it, ` +
			`and no room can forge another's mark, so a door in one room can trust a key from another. ` +
			`Take, drop and give work as you would hope."`, Options: []templates.Option{
			{Key: "1", Text: "Something else.", Next: "hello"},
			{Key: "2", Text: "Thank you."},
		}},

		// The Star Chart.
		{ID: "chart", Text: `"The Star Chart is the Warren's first puzzle. Its pieces are hidden in three rooms past the ` +
			`Threshold, just south of here: the library to its east, the tinker's workshop to its west, and the observatory, ` +
			`up from the library. Where are you with it?"`, Options: []templates.Option{
			{Key: "1", Text: "Where do I start?", Next: "start"},
			{Key: "2", Text: "I have a silver feather.", Next: "feather"},
			{Key: "3", Text: "I have a brass lens.", Next: "lens"},
			{Key: "4", Text: "I am at the telescope.", Next: "scope"},
			{Key: "5", Text: "Something else.", Next: "hello"},
		}},
		{ID: "start", Text: `"Books keep secrets. Go south to the Threshold, then east into the library, and read what lies ` +
			`on the lectern."`,
			Options: []templates.Option{
				{Key: "1", Text: "I am still stuck.", Next: "start2"},
				{Key: "2", Text: "Back to the Star Chart.", Next: "chart"},
				{Key: "3", Text: "Thank you."},
			}},
		{ID: "start2", Text: `"The lectern holds a riddle. Read it, then type answer and your word, as in answer kettle. ` +
			`The right word earns you a silver feather. While you are there, read atlas: it shows a number ` +
			`that is yours alone, and you will want it later."`, Options: unstuck},
		{ID: "feather", Text: `"Feathers are light, and lenses are ground by patient hands. ` +
			`The tinker's workshop is west of the Threshold."`, Options: []templates.Option{
			{Key: "1", Text: "I am still stuck.", Next: "feather2"},
			{Key: "2", Text: "Back to the Star Chart.", Next: "chart"},
			{Key: "3", Text: "Thank you."},
		}},
		{ID: "feather2", Text: `"In the workshop, pull lever to set the works turning (if someone stops them, pull it again), then ` +
			`assemble lens while they turn. The tinker wants the library's silver feather and only that one: ` +
			`a feather from any other room will not do. You leave with a brass lens."`, Options: unstuck},
		{ID: "lens", Text: `"A lens wants a telescope. The observatory is up from the library, and its keeper lets up ` +
			`only those who carry a brass lens."`, Options: []templates.Option{
			{Key: "1", Text: "I am still stuck.", Next: "lens2"},
			{Key: "2", Text: "Back to the Star Chart.", Next: "chart"},
			{Key: "3", Text: "Thank you."},
		}},
		{ID: "lens2", Text: `"Go into the library and climb up (u) with the lens in your pack. The telescope above has a dial, ` +
			`and the number it wants is yours alone: read atlas in the library to learn it."`, Options: unstuck},
		{ID: "scope", Text: `"The telescope's dial wants four digits, and they are different for everyone. ` +
			`Someone in the library wrote yours down."`, Options: []templates.Option{
			{Key: "1", Text: "I am still stuck.", Next: "scope2"},
			{Key: "2", Text: "Back to the Star Chart.", Next: "chart"},
			{Key: "3", Text: "Thank you."},
		}},
		{ID: "scope2", Text: `"Go down to the library and read atlas: it shows four digits that are yours alone. ` +
			`Climb back up and dial it, as in dial 1234 on telescope, with your digits. The star chart is yours."`,
			Options: unstuck},

		// Building a room.
		{ID: "build", Text: `"Every room here is a realm a player deployed. Yours registers itself from its init with ` +
			`world.RegisterRoom: a title, a blurb, a scene and the verbs it answers. Templates do the fiddly parts: ` +
			`doors, riddles, locks, and talk like mine."`, Options: []templates.Option{
			{Key: "1", Text: "How do I test it?", Next: "test"},
			{Key: "2", Text: "How do I put it in the world?", Next: "deploy"},
			{Key: "3", Text: "Where can I see one?", Next: "example"},
			{Key: "4", Text: "Something else.", Next: "hello"},
			{Key: "5", Text: "Thank you."},
		}},
		{ID: "test", Text: `"Write a kittest transcript: lines like alice> pull lever, with what the world should answer ` +
			`indented below. Run it with gno test, and the real world plays your room before any stranger does."`,
			Options: []templates.Option{
				{Key: "1", Text: "And then?", Next: "deploy"},
				{Key: "2", Text: "Back to building.", Next: "build"},
				{Key: "3", Text: "Thank you."},
			}},
		{ID: "deploy", Text: `"Deploy it with gnokey addpkg. A room with code waits, unlisted, until the stewards have read it ` +
			`and listed it; their page says what they check. Then dig your way in from the portal hall, south of the ` +
			`Threshold, with world.Dig. The signpost there has the steps."`, Options: []templates.Option{
			{Key: "1", Text: "Back to building.", Next: "build"},
			{Key: "2", Text: "Something else.", Next: "hello"},
			{Key: "3", Text: "Thank you."},
		}},
		{ID: "example", Text: `"Type @source in any room to read its code. Mine is short: one conversation, a noticeboard ` +
			`and a fountain. The library, the tinker and the observatory show riddles, item gates, locks, and a room ` +
			`telling everyone in it what just happened."`,
			Options: []templates.Option{
				{Key: "1", Text: "Back to building.", Next: "build"},
				{Key: "2", Text: "Thank you."},
			}},

		// Why strangers' code is safe.
		{ID: "safe", Text: `"Quite safe. When you act in a room, the world runs that stranger's code with the room's own ` +
			`authority and nothing more: it can answer you, but it cannot move you through a wall, touch another room, ` +
			`or hand out anything but its own items."`, Options: []templates.Option{
			{Key: "1", Text: "How can that be?", Next: "safe2"},
			{Key: "2", Text: "Something else.", Next: "hello"},
			{Key: "3", Text: "Thank you."},
		}},
		{ID: "safe2", Text: `"The world checks every answer against its own records before acting on it, and items carry ` +
			`their maker's mark. The stewards read a room's code before anyone may walk in. One thing is yours to do: ` +
			`a room's code runs in your transaction, so always send a small -max-deposit."`,
			Options: []templates.Option{
				{Key: "1", Text: "Something else.", Next: "hello"},
				{Key: "2", Text: "Thank you."},
			}},
	}}
}
