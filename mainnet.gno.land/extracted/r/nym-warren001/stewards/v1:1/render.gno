package stewards

import (
	"chain/runtime"
	"strings"

	"gno.land/p/moul/txlink/v0"
	world "gno.land/r/nym-warren001/world/v1"
)

// Render is the stewards' page on gnoweb, whatever the path: whether they
// are in office, who they are, what is open (with links to approve it and
// to read the code at stake), what they have done, and how listing works.
// It reads the world only through its free reads; every list is bounded
// (MaxOpen proposals, ActsKept acts); a steward's words go through esc.
// Page text lives in function bodies, not package constants, which every
// transaction would load.
func Render(path string) string {
	w := world.WorldJSON()
	wp := field(w, "path")
	out := "# Warren stewards\n\n" +
		"The council that governs [the Warren](" + web(wp) + "): it lists rooms after reading their code, unlists rooms that " +
		"turn out hostile, and names the spawn and the world's successor. Every act needs the approval of enough of its " +
		"stewards, and carries its reason. [Changelog](" + web(wp) + ":changelog) · [Code](" + web(self) + "$source)\n\n"

	switch policy := field(w, "policy"); {
	case policy == self:
		out += "**In office.** Only this council can list, unlist, set the spawn or hand governance on.\n\n"
	case field(w, "offeredPolicy") == self:
		out += "**Offered office.** The world has offered governance to this council, which takes it with a proposal of kind `accept`.\n\n"
	case policy == "":
		out += "**Not in office.** The world's admin governs until it offers governance to this council and the council accepts.\n\n"
	default:
		out += "**Out of office.** The world is governed by [" + policy + "](" + web(policy) + ").\n\n"
	}

	out += "## Stewards\n\n" + count(len(members), "steward", "stewards") + "; an act needs " +
		count(threshold, "approval", "approvals") + ":\n\n"
	for _, m := range members {
		out += "- `" + m.String() + "`\n"
	}

	out += "\n## Open proposals\n\n"
	if len(open) == 0 {
		out += "None.\n"
	}
	h := runtime.ChainHeight()
	for _, p := range open {
		out += "- **#" + itoa(p.id) + " · " + what(wp, p.kind, p.target, p.slug) + "**\n" +
			"  - proposed by `" + short(p.by) + "` at height " + itoa(int(p.height)) + "; approvals " + itoa(len(p.approvals)) +
			" of " + itoa(threshold) + ": " + names(p.approvals) + "\n  - reason: " + esc(p.reason) + "\n"
		if end := p.height + Lifetime; h >= end {
			out += "  - expired at height " + itoa(int(end)) + "\n"
		} else {
			id := itoa(p.id)
			out += "  - [Approve #" + id + "](" + txlink.Realm(self).Call("Approve", "id", id) + ") · [Cancel](" +
				txlink.Realm(self).Call("Cancel", "id", id) + ") (its proposer only) · open until height " + itoa(int(end)) + "\n"
		}
	}

	out += "\n## Recent acts\n\nThe last " + itoa(ActsKept) + " at most, the latest done first:\n\n"
	if nacts == 0 {
		out += "None yet.\n"
	}
	for i := nacts - 1; i >= 0 && i >= nacts-ActsKept; i-- {
		// height, id, kind, target, slug, approvers, reason (record)
		e := acts[i%ActsKept]
		at, e := next(e, digitLo, 0)
		id, e := next(e, digitLo, 0)
		kind, e := next(e, 0, lowerHi)
		target, e := next(e, pathLo, pathHi)
		slug, e := next(e, pathLo, pathHi)
		list, reason := next(e, digitLo|1<<',', lowerHi)
		by := []address{}
		for list != "" {
			a := run(list, digitLo, lowerHi)
			by = append(by, address(a))
			list = strings.TrimPrefix(list[len(a):], ",")
		}
		out += "- height " + at + " · **#" + id + " · " + what(wp, kind, target, slug) + "** · approved by " + names(by) +
			" · " + esc(reason) + "\n"
	}
	return out + howTo(wp)
}

// what says what an act does, with links to the room (its ghost page in the
// world at wp, and its code) or the realm it names.
func what(wp, kind, target, slug string) string {
	switch {
	case slug != "":
		return kind + " [" + slug + "](" + web(wp) + ":ghost/" + slug + ") ([code](" + web(target) + "$source))"
	case kind == "successor" || kind == "policy":
		if target == "" {
			return kind + ": withdraw the offer"
		}
		return kind + " [" + target + "](" + web(target) + ") ([code](" + web(target) + "$source))"
	case kind == "accept":
		return "accept the governance the world offered"
	case kind == "threshold":
		return "threshold " + target
	}
	return kind + " `" + target + "`"
}

// count is "1 steward" or "3 stewards".
func count(n int, one, many string) string {
	if n == 1 {
		return "1 " + one
	}
	return itoa(n) + " " + many
}

// names lists addresses, short: "`g1abcd…wxyz`, `g1efgh…stuv`".
func names(as []address) string {
	s := ""
	for i, a := range as {
		if i > 0 {
			s += ", "
		}
		s += "`" + short(a) + "`"
	}
	return s
}

// howTo is the page's fixed text, for the world at wp.
func howTo(wp string) string {
	return "\n## How listing works\n\n" +
		"A room that brings code (a handler or a describe func) registers **unlisted**: nobody can dig a way into it, and " +
		"its code runs for no one, until this council lists it. Its code would run in its visitors' transactions, under its " +
		"own authority, so before approving `list` a steward reads it (the code link above) and checks that:\n\n" +
		"1. **It is public and stays as read.** It is a deployed realm whose code is on chain for anyone to read, and not a " +
		"private package, which its deployer could replace after the review.\n" +
		"2. **It does not make visitors pay.** Its describe func and handler store nothing in their own realm on a visitor's " +
		"command. The visitor's storage deposit pays for every byte a room stores in the visitor's transaction, and the " +
		"chain refunds a deposit to whoever frees the bytes, so a room's owner could free them and keep the money. " +
		"Rooms built only from Warren's templates store nothing.\n" +
		"3. **It is not hostile.** It does not pose as the world or another room, flood players with text, or show what " +
		"would harm them, and its title, blurb and scene are what they claim. (Its code cannot call the world while it " +
		"runs: the world refuses.)\n" +
		"4. **Nothing its owner can change later.** No exported function changes what its handler or describe func does " +
		"(a switch that starts storing, or other text), and nothing it would show through `world.UpdateRoom`, which its " +
		"owner may call at any time, is something you would refuse.\n\n" +
		"Rooms waiting for review appear in the world's [changelog](" + web(wp) + ":changelog), marked \"to be listed " +
		"once whoever governs listing has read its code\". A listed room that turns out otherwise is unlisted the same " +
		"way; players in it are sent to the spawn.\n\n" +
		"## How the council decides\n\n" +
		"A steward calls `Propose(kind, target, reason)`; that counts as their approval. The act is done in the " +
		"transaction of the approval that reaches the threshold, and if the world refuses it, its refusal is the " +
		"answer and nothing changes. A proposal stays open for " + itoa(Lifetime) + " blocks, and only its proposer can " +
		"cancel it. Each steward may have " + itoa(MaxEach) + " proposals open at once. A steward who is removed takes " +
		"their approvals and their open proposals along, and the threshold can never exceed the number of stewards.\n\n" +
		// A list, not a table: on a phone a three-column table broke the
		// kind names (`succes`/`sor`) inside their code spans.
		"The kinds, with their targets:\n\n" +
		"- `list`, `unlist` (a room, by path or slug): lists or unlists it.\n" +
		"- `spawn` (a listed room): makes it where newcomers arrive.\n" +
		"- `successor` (a world path, or none to withdraw the offer): offers the world's succession, which the new world accepts.\n" +
		"- `policy` (a realm path, or none to withdraw the offer): offers governance to another realm, which it accepts.\n" +
		"- `accept` (no target): takes the governance the world offered this council.\n" +
		"- `addmember`, `removemember` (an address): changes the council, at most " + itoa(MaxStewards) + " stewards.\n" +
		"- `threshold` (1 to the number of stewards): changes how many must approve.\n\n" +
		// The fee is the chain's minimum for that gas (1 ugnot per 1000):
		// gas fees are not refunded, and an act costs 8 to 17M gas.
		"Sign with your main key (a session key cannot govern) and cap the deposit:\n\n" +
		"```\ngnokey maketx call -pkgpath " + self + " -func Approve \\\n  -args 1 -gas-fee 50000ugnot -gas-wanted 50000000 \\\n" +
		"  -max-deposit 500000ugnot -broadcast -chainid " + runtime.ChainID() + " \\\n  -remote <rpc> <your-key>\n```\n"
}
