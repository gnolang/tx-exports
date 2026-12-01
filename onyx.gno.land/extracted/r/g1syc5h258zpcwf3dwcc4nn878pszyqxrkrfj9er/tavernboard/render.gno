package tavernboard

import (
	"gno.land/p/nt/ufmt/v0"
)

// Render shows the board as Markdown on gnoweb.
func Render(path string) string {
	out := "# 🍺 " + boardName + "\n\n"
	out += boardDesc + "\n\n"

	open, claimed, done := 0, 0, 0
	quests.Iterate("", "", func(key string, value any) bool {
		switch value.(*Quest).status {
		case StatusOpen:
			open++
		case StatusClaimed:
			claimed++
		case StatusDone:
			done++
		}
		return false
	})
	out += ufmt.Sprintf("**%d quests · %d open · %d claimed · %d done**\n\n", nextID, open, claimed, done)

	if nextID == 0 {
		out += "No quests yet. Be the first to post one — the board is hungry for work!\n\n"
	} else {
		quests.Iterate("", "", func(key string, value any) bool {
			out += value.(*Quest).String()
			return false
		})
	}

	out += "## How to use\n\n"
	out += "All commands run with `gnokey` against the Onyx testnet. Replace `tavern` with your own key name.\n\n"
	out += "### Post a quest (reward is escrowed)\n\n"
	out += "```sh\n"
	out += "gnokey maketx call \\\n"
	out += "  -pkgpath \"gno.land/r/g1syc5h258zpcwf3dwcc4nn878pszyqxrkrfj9er/tavernboard\" \\\n"
	out += "  -func \"PostQuest\" -send 1000000ugnot \\\n"
	out += "  -args \"Fix the tavern sign\" -args \"Repaint the wooden sign by the door.\" -args 1000000 \\\n"
	out += "  -gas-fee 5000ugnot -gas-wanted 5000000 \\\n"
	out += "  -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 \\\n"
	out += "  tavern\n"
	out += "```\n\n"
	out += "### Claim, complete, cancel\n\n"
	out += "```sh\n"
	out += "# Claim quest #1 (anyone except the poster)\n"
	out += "gnokey maketx call -pkgpath \"gno.land/r/g1syc5h258zpcwf3dwcc4nn878pszyqxrkrfj9er/tavernboard\" -func \"ClaimQuest\" -args 1 -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 tavern\n\n"
	out += "# Complete quest #1 (poster only — pays the reward to the claimer)\n"
	out += "gnokey maketx call -pkgpath \"gno.land/r/g1syc5h258zpcwf3dwcc4nn878pszyqxrkrfj9er/tavernboard\" -func \"CompleteQuest\" -args 1 -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 tavern\n\n"
	out += "# Cancel quest #1 (poster only, while still open — refunds the reward)\n"
	out += "gnokey maketx call -pkgpath \"gno.land/r/g1syc5h258zpcwf3dwcc4nn878pszyqxrkrfj9er/tavernboard\" -func \"CancelQuest\" -args 1 -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 tavern\n\n"
	out += "# Give a claimed quest back (claimer only)\n"
	out += "gnokey maketx call -pkgpath \"gno.land/r/g1syc5h258zpcwf3dwcc4nn878pszyqxrkrfj9er/tavernboard\" -func \"ReleaseQuest\" -args 1 -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.latest.testnets.gno.land:443 tavern\n"
	out += "```\n\n"
	out += "Rules: the reward is locked in the realm when a quest is posted. It can only leave through `CompleteQuest` (to the claimer) or `CancelQuest` (back to the poster). There is no other way to withdraw funds — not even for the board keeper.\n"
	return out
}
