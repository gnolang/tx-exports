package yonder

import (
	"chain/runtime"

	"gno.land/p/g1wz5vrc6880p468p8lye09jjd6se5g207r3s7uw/yonder/render"
)

// network describes the chain this realm is running on, so the guide can
// give settings and commands that work here: Gno.land mainnet, the Onyx
// testnet, a local gnodev, or anything else.
type network struct {
	name, chainID string
	rpc           string // for a wallet
	remote        string // for gnokey
	local         bool
	web           string // gnoweb, for links shared outside it
	test          bool   // its GNOT is worth nothing
}

// coin is what fees are paid in here, worded so that nobody takes real money
// for play money.
func (n network) coin() string {
	if n.test {
		return "test GNOT"
	}
	return "GNOT"
}

func currentNetwork() network { return networkFor(runtime.ChainID()) }

// networkFor knows the test chains by name. Any other chain is taken to use
// real money.
func networkFor(id string) network {
	switch id {
	case "gnoland-1":
		return network{name: "Gno.land mainnet", chainID: id, rpc: "https://rpc.gno.land:443", remote: "https://rpc.gno.land:443", web: "https://gno.land"}
	case "onyx-1":
		return network{name: "Onyx, the Gno.land testnet", chainID: id, rpc: "https://rpc.onyx.testnets.gno.land:443", remote: "https://rpc.onyx.testnets.gno.land:443", web: "https://onyx.testnets.gno.land", test: true}
	case "dev":
		return network{name: "your local gnodev", chainID: id, rpc: "http://127.0.0.1:26657", remote: "tcp://127.0.0.1:26657", local: true, web: "http://127.0.0.1:8888", test: true}
	default:
		return network{name: "the " + id + " network", chainID: id}
	}
}

// pkgPath is the realm's package path, for gnokey.
const pkgPath = "gno.land" + realmURL

// renderGuide is the How to play page: the four steps from no wallet to a
// star with your name on it, with the exact settings for this network.
func renderGuide() string { return guideFor(currentNetwork()) }

func guideFor(net network) string {
	out := "# How to play\n\n"
	out += render.Image("The four steps of a discovery: get a wallet, get some GNOT, find an unclaimed star, claim it", render.GuideSVG()) + "\n\n"
	out += "Exploring Yonder is free and needs nothing. To put your name in the galaxy's history, **claim stars**: "
	out += "the first wallet to claim a star is recorded on chain as its discoverer, for good. "
	out += "Claimed so far: **" + plural(discoveries.Size(), "star") + "**, by " + plural(explorers.Size(), "explorer") + ". "
	out += "[Why on a blockchain?](#why-on-a-blockchain)\n\n"
	out += "## The game in 60 seconds\n\n"
	out += "1. **Claim stars.** The first wallet to claim a star is its discoverer forever. Your first claim can be anywhere.\n"
	out += "2. **Fly on fuel.** Your ship waits at your last claim. Each flight costs 1 fuel per 10 cells, and fuel comes back about one every " + itoa(fuelBlocks*render.BlockTenths/600) + " minutes. A full tank buys a hyperjump to anywhere.\n"
	out += "3. **Score points.** Rare hot stars (O, B, A) and habitable worlds are worth the most, each day's bounty doubles one kind of star, and landing can turn up a probe, a wreck or even an alien relic.\n"
	out += "4. **Come back daily.** A new star of the day and bounty every day, streaks for claiming on days in a row, and badges, ranks and records to collect.\n"
	out += "5. **Pick a side.** Join Amber or Azure Fleet: your points race for your team.\n\n"
	out += "**To make your first claim, follow steps 1 to 4.** Everything after that can wait.\n\n"
	out += button(startURL(), startLabel, "") + " " + button(realmURL+":explorers", "Top explorers", "outline") + "\n\n"

	// Step 1
	out += "## 1. Get a wallet\n\n"
	if net.local {
		out += "> [!NOTE]\n> This is " + net.name + ", a private test chain on your computer. Use a key from your local `gnokey`; it was funded when gnodev started.\n\n"
	}
	out += "<gno-columns>\n"
	out += "**Install Adena**, the Gno.land browser wallet, from [adena.app](https://adena.app), and create an account.\n"
	out += "<gno-columns-sep>\n"
	out += "**Keep your recovery phrase secret.** Write it on paper. Nobody from Yonder will ever ask for it.\n"
	out += "</gno-columns>\n\n"
	out += "**Then switch Adena to " + net.name + ".** Pick it from the network list, or add it as a custom network:\n\n"
	out += "| Setting | Value |\n|---|---|\n| Chain ID | `" + net.chainID + "` |\n"
	if net.rpc != "" {
		out += "| RPC URL | `" + net.rpc + "` |\n"
	}
	out += "\n"
	if net.test {
		out += "> [!INFO]\n> This is a test network: its GNOT has no money value, and nothing you do here can cost you real funds.\n\n"
	} else {
		out += "> [!WARNING]\n> GNOT here is **real money**. Every claim spends some of it, a claim cannot be undone, and what it costs is not refunded.\n\n"
	}

	// Step 2
	if net.test {
		out += "## 2. Get free test GNOT\n\n"
	} else {
		out += "## 2. Get GNOT\n\n"
	}
	switch {
	case net.local:
		out += "Your local keys already hold test GNOT. Skip ahead.\n\n"
	case net.test:
		out += "Open the [Gno.land Faucet Hub](https://faucet.gno.land), choose **" + net.name + "**, and paste your wallet address (it starts with `g1`). "
		out += "Test GNOT arrives in a few seconds.\n\n"
	default:
		out += "Send GNOT to your wallet from an exchange that sells it, or ask a friend who has some. Nothing hands it out for free here. "
		out += "Check your address (it starts with `g1`) twice: a transfer cannot be undone.\n\n"
	}
	out += "Your first claim costs about **1 to 1.5 " + net.coin() + "**, later ones about **0.5**, and joining a fleet about **0.2**. "
	out += "Most of it is a deposit for the bytes saved on chain; the rest is a fee for the work. Your wallet shows the amount before you approve.\n\n"

	// Step 3
	out += "## 3. Find a star nobody has claimed\n\n"
	out += "**First time? " + startLabel + ".** The middle of the map is where new pilots begin. Open a star there; its page says whether it is taken and what it is worth.\n\n"
	out += button(startURL(), startLabel, "") + "\n\n"
	out += "Or [warp to a random star](" + realmURL + ":warp?n=1). **Your first claim can be anywhere**, and it is where your ship lands.\n\n"
	out += "<gno-details summary=\"What each star is worth\">\n\n" + pointsTable()
	out += "**Today's bounty** doubles the points of every star that matches it: " + bountyTexts[bountyOf(dayOf(runtime.ChainHeight()))] + ". Sector maps mark the matches.\n\n</gno-details>\n\n"

	// Step 4
	out += "## 4. Claim it\n\n"
	out += "1. On the star's page press **Fly here and claim**, or in your cockpit press **Claim**. A form opens with the star's coordinates already filled in.\n"
	out += "2. Press **Execute**. Adena opens and shows the call: `Discover` on Yonder, with the star's `x` and `y`.\n"
	out += "3. Check it and **approve**. After a few seconds, reload the star's page: it now reads **Discovered by** your address, with your certificate of discovery.\n\n"
	out += "**Then see what you found.** Landing can turn up something worth bonus points. Nobody can see it on the star's page beforehand: "
	out += "it depends on the star, on you, and on the block you land on.\n\n"
	out += "<gno-details summary=\"What you might find on arrival\">\n\n" + foundOddsTable() + "The rest of the time: nothing but starlight.\n\n</gno-details>\n\n"
	out += "<gno-details summary=\"Prefer the terminal? Claim with gnokey\">\n\n"
	out += "Replace `X`, `Y` and `YOUR_KEY` (the name of your key in `gnokey list`). Use `-args=` for negative numbers.\n\n"
	remote := net.remote
	if remote == "" {
		remote = "YOUR_RPC"
	}
	out += "```\ngnokey maketx call -pkgpath \"" + pkgPath + "\" -func Discover -args=X -args=Y -gas-fee 50000ugnot -gas-wanted 40000000 -broadcast -chainid " + net.chainID + " -remote " + remote + " YOUR_KEY\n```\n\n"
	out += "A successful claim prints `OK!` and a `Discovery` event with the star's name.\n\n"
	out += "</gno-details>\n\n"

	// After the first claim: folded, to read when it matters.
	out += "## After your first claim\n\n"
	out += "Open whichever you need.\n\n"
	out += "<gno-details summary=\"Fly your ship: fuel and hyperjumps\">\n\n"
	out += "Your first claim lands your ship at that star with a full tank. After that, **each claim flies your ship to the new star**, and flying costs fuel:\n\n"
	out += "| | |\n|---|---|\n"
	out += "| A flight | 1 fuel for every 10 cells, or part of 10 |\n"
	out += "| Refuelling | 1 fuel every " + itoa(fuelBlocks) + " blocks, about 6 minutes |\n"
	out += "| Your tank | " + itoa(tankSizes[0]) + " fuel, growing with your rank up to " + itoa(tankSizes[len(tankSizes)-1]) + " |\n"
	out += "| A hyperjump | To any star in the galaxy, for a full tank; claiming the star you land on takes no more fuel |\n\n"
	out += "So **plan a route**: hop between close stars to make your fuel go far, travel out to a rare blue glow on the map, "
	out += "or save a full tank to hyperjump to the star of the day before anyone else gets there. "
	out += "Coming stars of the day are kept for their day, so the race starts for everyone at once. "
	out += "Your [cockpit](" + realmURL + ":cockpit) scans the stars in reach and shows each one's class and distance, with a **Claim** button. "
	out += "To hyperjump, press **Hyperjump here** on any star's page and sign, just like a claim.\n\n"
	out += "</gno-details>\n\n"

	// The fleets
	out += "<gno-details summary=\"Join a fleet\">\n\n"
	out += "After your first claim, press **Join Amber Fleet** or **Join Azure Fleet** in your cockpit or on the home page, and sign. "
	out += "Your points so far join that fleet, and so does everything you earn after. "
	out += "**A side is chosen once.** To keep the race close, neither fleet can run more than " + itoa(fleetGap) + " pilots ahead of the other. "
	out += "Bring a friend into yours.\n\n"
	out += "**Season 1** lasts " + plural(seasonDays, "day") + " from the day Yonder went live. " + seasonNote(runtime.ChainHeight()) + " "
	out += "The fleet with more points at the end wins, and the result goes into the Hall of records for good. The fleets keep scoring afterwards.\n\n"
	out += "</gno-details>\n\n"

	// Names, badges and ranks
	out += "<gno-details summary=\"Names, badges and ranks\">\n\n"
	out += "- **Name your star:** as its discoverer you may give it a two-word name, such as *Quiet Harbor*, once and for good. Press **Name this star** on its page.\n"
	out += "- **Collect badges:** claim on 3 days in a row for the **Regular** badge; your cockpit counts your streak.\n"
	out += "- **Climb the ranks:** from Cadet to Legend, each rank bringing a bigger fuel tank.\n\n"
	out += "| Rank | Points | Fuel tank |\n|---|---|---|\n"
	for i := range rankNames {
		out += "| " + rankNames[i] + " | " + itoa(rankPoints[i]) + " | " + itoa(tankSizes[i]) + " |\n"
	}
	out += "\n| Badge | How to earn it |\n|---|---|\n"
	for b := 0; b < badgeCount; b++ {
		out += "| " + badgeNames[b] + " | " + badgeHow[b] + " |\n"
	}
	out += "\n</gno-details>\n\n"

	// Why a chain
	out += "## Why on a blockchain?\n\n"
	out += "**Exploring is free: you only pay to make history.** Every star is computed for free, on demand, so looking costs nothing. "
	out += "You pay gas only when you write something into the galaxy's history, and that buys a record nobody can change, not even Yonder's maker.\n\n"
	out += "<gno-details summary=\"What is free, and what the fee buys\">\n\n"
	out += "| Free, no wallet needed | Costs a little gas |\n|---|---|\n"
	out += "| Every page: stars, planets, maps, warps, logbooks, the leaderboard | Claiming a star (and the flight there) |\n"
	out += "| Your cockpit and the galaxy map | Naming a star you discovered |\n"
	out += "| Reading the data as JSON for your own app | A hyperjump, or a postcard from Yonder Post |\n\n"
	out += "What that fee buys is what an ordinary game website cannot promise:\n\n"
	out += "| An ordinary game website | Yonder |\n|---|---|\n"
	out += "| The leaderboard is the owner's database: they can edit, reset or fake it | Nobody can change a claim, not even Yonder's maker. Yonder has no admin, and its code can never be edited once deployed |\n"
	out += "| When the server shuts down, the game and your progress are gone | There is no Yonder server to shut down: as long as the chain runs, so does the game, and the daily bounty keeps changing on its own |\n"
	out += "| You trust that the rules are applied fairly | The rules are public [source code](" + realmURL + "$source), enforced by the chain for everyone, its maker included |\n"
	out += "| Being first means little: the owner could give the title to anyone | Each star can be discovered first exactly once, by one person, recorded with the block it happened in |\n"
	out += "| Your progress is locked inside one app | Any app can build on your discoveries without asking: [Yonder Post](" + postURL + ") already does |\n"
	out += "| You sign up with an email and a password | Your wallet is your account, and your gno.land username shows up by itself |\n\n"
	if net.test {
		out += "Gas is paid in GNOT. On a test network like this one, GNOT has no money value and is free.\n\n"
	} else {
		out += "Gas is paid in GNOT, which here is real money.\n\n"
	}
	out += "</gno-details>\n\n"

	// Rules
	out += "## Rules and questions\n\n"
	out += "<gno-details summary=\"Fair play\">\n\n"
	out += "| Rule | Why |\n|---|---|\n"
	out += "| The first claim wins, for good | A discovery is history: it cannot be undone, sold or moved |\n"
	out += "| One claim per explorer per block (about 4 seconds) | Nobody can sweep up the galaxy with a script |\n"
	out += "| Flights cost fuel, and fuel refills slowly | Distance matters, and nobody can claim faster than their fuel allows |\n"
	out += "| Only wallets can claim, not other contracts | Every discovery is made by a person |\n"
	out += "| Names come from two set word lists | Names stay on chain for good, so there is nothing offensive to write |\n"
	out += "| One wallet per person, please | The leaderboard should show explorers, not spare wallets |\n\n"
	out += "</gno-details>\n\n"

	// Questions
	out += "<gno-details summary=\"My claim failed. Why?\">\n\n"
	out += "- **already discovered**: someone got there first. Find another star.\n"
	out += "- **the flight needs N fuel**: the star is too far from your ship for the fuel you have. Claim a closer star, or wait for fuel to refill.\n"
	out += "- **a hyperjump takes a full tank**: wait until your tank is full; your cockpit says when.\n"
	out += "- **one discovery per block**: you claimed twice within a few seconds. Wait a moment and retry.\n"
	if net.test {
		out += "- **insufficient funds**: top up at the faucet.\n"
	} else {
		out += "- **insufficient funds**: add more GNOT to your wallet.\n"
	}
	out += "- **wrong chain ID**: switch your wallet to " + net.name + " (chain ID `" + net.chainID + "`).\n\n"
	out += "</gno-details>\n\n"
	out += "<gno-details summary=\"Does claiming change the star?\">\n\n"
	out += "No. Every star is computed from its coordinates and looks the same for everyone, forever. "
	out += "Your claim is the only thing saved: your address, the block, and the points.\n\n"
	out += "</gno-details>\n\n"
	out += "<gno-details summary=\"Can I rename my star?\">\n\n"
	out += "No. A star can be named once, by its discoverer, and the name is for good. Take your time choosing.\n\n"
	out += "</gno-details>\n\n"
	out += "<gno-details summary=\"Why does it show @names for some explorers?\">\n\n"
	out += "Yonder reads gno.land's own username registry. Register a name on gno.land and it appears everywhere in Yonder instead of your address.\n\n"
	out += "</gno-details>\n\n"
	out += "<gno-details summary=\"Where can I see my discoveries?\">\n\n"
	out += "Open your [cockpit](" + realmURL + ":cockpit), or click your address on [Top explorers](" + realmURL + ":explorers) or on any star you discovered. "
	out += "Your logbook shows your rank, your badges, the star classes you have collected, and every star you found, newest first.\n\n"
	out += "</gno-details>\n\n"
	out += "<gno-details summary=\"Can other apps use my discoveries?\">\n\n"
	out += "Yes. Any realm can call `DiscoveredBy(x, y)` to find who discovered a star and when, "
	out += "`StarNickname(x, y)` for a star's name, `ExplorerStats(addr)` for an explorer's points and rank, `Ship(addr)` for where their ship is and its fuel, "
	out += "and can import the `cosmos` package to see the very same universe. Apps outside the chain can read the same records as JSON at `api/stats` and its neighbours. "
	out += "[Yonder Post](" + postURL + ") does exactly that: it sends postcards from Yonder's stars, "
	out += "each one noting the star's discoverer.\n\n"
	out += "</gno-details>\n\n"
	out += "## Ready?\n\nSomewhere out there is a blue giant nobody has seen yet.\n\n"
	out += button(startURL(), startLabel, "") + " " + button(realmURL+":warp?n=1", "Warp to a random star", "outline") + "\n"
	return out
}
