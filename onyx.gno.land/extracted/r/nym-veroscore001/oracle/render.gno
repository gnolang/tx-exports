package oracle

import (
	"crypto/bech32"
	"encoding/hex"
	"strconv"
	"strings"

	"gno.land/r/sys/users"
)

// Render serves three pages to gnoweb: the home page (path ""), one wallet (path
// ":g1...", or ":check?addr=g1..." from the form on the home page) and how the scores are
// made (path ":formula"). Every value shown from state passed a format check on the way
// in (addresses, the plain inputs link, agent labels) and is escaped again on the way out;
// usernames come from another realm and are shown only when they are plain names. No page
// walks the list of proven wallets: each reads a few entries by key.
func Render(path string) string {
	page, query := path, ""
	if i := strings.IndexByte(path, '?'); i >= 0 {
		page, query = path[:i], path[i+1:]
	}
	switch page {
	case "":
		return renderHome()
	case "formula":
		return renderFormula()
	case "check":
		// Spaces pasted around an address arrive as "+" or "%20"; an address has neither.
		page = strings.ReplaceAll(queryValue(query, "addr"), "%20", "")
		page = strings.ToLower(strings.Trim(page, " +"))
	}
	addr, ok := canonical(address(page)) // capitals or a bech32m checksum show the same wallet
	if !ok {
		return "# Not a wallet\n\nThat is not a gno.land address. Check one here:\n\n" + checkForm() +
			"\n[Back to Vero](" + link("") + ")\n"
	}
	return renderWallet(addr)
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Vero\n\n")
	b.WriteString("**Oracle of Proof.** Two scores for every gno.land wallet, from its public history: what the key did on gno.land, and what the same key did on AtomOne and the Cosmos Hub.\n\n")
	b.WriteString("- **Person**, 0 to 100: how costly this wallet would be to fake.\n")
	b.WriteString("- **Contribution**, 0 to 100: what it built and did for gno.land.\n\n")
	b.WriteString("Any realm reads these scores in one line. An airdrop, a poll or a faucet can then let in wallets with a real history instead of every fresh key: wallets made by a script have no history, so they score close to 0.\n\n")
	b.WriteString("**[Check your wallet on the Vero website](" + siteURL + ")**: it shows where every point comes from, and brings your facts on chain with Adena. [How the scores are made](" + link("formula") + "). [Source code](" + codeURL + ").\n\n")

	b.WriteString("## Check a wallet\n\n")
	b.WriteString(checkForm())
	b.WriteString("\nOr add the address after this realm's path: `" + pagePath() + ":g1...`\n\n")

	b.WriteString("## Latest snapshot\n\n")
	if len(snapshots) == 0 {
		b.WriteString("No snapshot posted yet.\n\n")
	} else {
		s := snapshots[len(snapshots)-1]
		b.WriteString("- **" + num(int64(s.Total)) + "** " + plural(s.Total, "wallet") + ", their facts read at gnoland-1 height " + num(s.Height) + ".\n")
		b.WriteString("- Root `" + hex.EncodeToString(s.Root) + "`, posted at this chain's height " + num(s.PostedAt) + ".\n")
		if s.Inputs != "" {
			b.WriteString("- Published leaves, to rebuild the root yourself: " + inputsLink(s.Inputs) + "\n")
		}
		if len(snapshots) > 1 {
			p := snapshots[len(snapshots)-2]
			b.WriteString("- The previous root `" + hex.EncodeToString(p.Root)[:16] + "` (height " + num(p.Height) + ") still accepts proofs.\n")
		}
		b.WriteString("\n")
	}
	b.WriteString("**" + num(int64(proven.Size())) + "** " + plural(proven.Size(), "wallet") + " brought on chain so far.\n\n")

	b.WriteString("## How it works\n\n")
	b.WriteString("1. A scorer reads public history up to one gnoland-1 height and writes one line of facts per wallet, a leaf: genesis airdrops, days active, realms used, packages and their users, and the same key's age, votes and stake on AtomOne.\n")
	b.WriteString("2. It posts the Merkle root of all the leaves here and publishes the leaves, so anyone can rebuild the root and check it.\n")
	b.WriteString("3. Anyone brings a wallet's facts on chain with a proof against the root, `Prove(leaf, index, aunts)`. A proof passes against the newest root or the one before it, and older facts never replace newer ones.\n")
	b.WriteString("4. This realm turns the facts into scores with the formula in its code. People who score 50 or more can vouch for others, and an agent wallet answers to the person who owns it.\n\n")

	b.WriteString("## Use it in your realm\n\n```go\nimport vero \"" + selfPath + "\"\n\n")
	b.WriteString("// people only: other realms, agents and wallets under the bar are refused\n")
	b.WriteString("caller := cur.Previous()\n")
	b.WriteString("if !caller.IsUser() || !vero.IsHuman(caller.Address(), 50) {\n\tpanic(\"people only\")\n}\n\n")
	b.WriteString("person := vero.PersonScore(addr)             // 0 to 100, vouches included\n")
	b.WriteString("contribution := vero.ContributionScore(addr) // 0 to 100\n")
	b.WriteString("facts, ok := vero.FactsOf(addr)              // weigh the raw facts your own way\n```\n\n")
	b.WriteString("Or the caller carries its own proof, checked inside your transaction and stored nowhere. Proofs are public, so always compare the wallet with the caller:\n\n")
	b.WriteString("```go\nwallet, score, _, valid := vero.Check(leaf, index, aunts)\n")
	b.WriteString("if !valid || wallet != caller.Address() || score < 50 {\n\tpanic(\"bring a valid proof for your own wallet\")\n}\n```\n\n")
	b.WriteString("Apps read `Status()` and `Wallet(addr)`, which return JSON.\n\n")

	b.WriteString("## Bring a wallet's facts on chain\n\n")
	b.WriteString("The easiest way is the [Vero website](" + siteURL + "): check a wallet there and send its proof with Adena. By hand, the leaf, its index and the proof come from the published leaves of the latest snapshot. Anyone may send them: the facts are public, and only a leaf from the tree passes.\n\n")
	b.WriteString("<gno-form exec=\"Prove\">\n  <gno-input name=\"leaf\" placeholder=\"Leaf, like v1;g1...;gs=1;gd=14;...\" />\n  <gno-input name=\"index\" type=\"number\" placeholder=\"Index in the snapshot\" />\n  <gno-input name=\"aunts\" placeholder=\"Proof: the sibling hashes as one hex string\" />\n</gno-form>\n\n")

	b.WriteString("## What it cannot do\n\n")
	b.WriteString("It makes faking a person more expensive. It does not prove that one person holds only one wallet, and it labels no one: it shows facts and scores.\n")
	return b.String()
}

// personGroups and contributionGroups are the parts of each score shown on a wallet page,
// as indexes into personFactPoints and contributionFactPoints.
var personGroups = []struct {
	label string
	max   int
	facts []int
}{
	{"Roots: the same key in airdrops long ago", 30, []int{0, 3, 4}},
	{"gno.land: days active and realms used", 35, []int{1, 2}},
	{"AtomOne: age, votes and stake", 25, []int{5, 6, 7}},
}

var contributionGroups = []struct {
	label string
	max   int
	facts []int
}{
	{"Builder: packages, importers and users", 60, []int{0, 1, 2}},
	{"Governance and network", 40, []int{3, 4}},
}

// factLabels say each leaf fact in plain words, in leafKeys order.
var factLabels = []string{
	"In gno.land's genesis airdrop",
	"Days active on gno.land",
	"Realms used on gno.land",
	"Same key in AtomOne's genesis airdrop",
	"Same key in the Cosmos Hub's 2021 genesis",
	"Days since its first AtomOne transaction",
	"AtomOne proposals voted on",
	"Days with ATONE staked",
	"Packages deployed on gno.land",
	"Other namespaces importing them",
	"Wallets using its realms",
	"GovDAO member",
	"gno.land validator",
}

func renderWallet(addr address) string {
	var b strings.Builder
	a := addr.String()
	b.WriteString("# Wallet " + a + "\n\n")
	if name := plainName(addr); name != "" {
		b.WriteString("Username [@" + mdText(name) + "](/u/" + name + ")\n\n")
	}
	agentOf, isAg := AgentOwner(addr)
	base, vouch := basePerson(addr), vouchPoints(addr)
	person := personTotal(addr, base)
	f := storedFacts(addr)
	b.WriteString("| Score | |\n|---|---|\n")
	b.WriteString("| Person | **" + strconv.Itoa(person) + "** of 100 |\n")
	b.WriteString("| Contribution | **" + strconv.Itoa(ContributionScore(addr)) + "** of 100 |\n\n")
	if isAg {
		b.WriteString("> [!NOTE]\n> This wallet is a registered agent of " + walletLink(agentOf) + ". An agent scores 0 as a person: check its owner instead.\n\n")
	}

	b.WriteString("## Person\n\n| Part | Points | Up to |\n|---|---|---|\n")
	var pf, cf []int
	if f != nil {
		pf, cf = personFactPoints(f), contributionFactPoints(f)
	}
	for _, g := range personGroups {
		b.WriteString("| " + g.label + " | " + groupPoints(pf, g.facts) + " | " + strconv.Itoa(g.max) + " |\n")
	}
	b.WriteString("| Username | " + strconv.Itoa(nameScore(addr)) + " | " + strconv.Itoa(namePoints) + " |\n")
	b.WriteString("| **Base**, facts and username | " + strconv.Itoa(base) + " | 100 |\n")
	b.WriteString("| Vouches that count, 5 each | " + strconv.Itoa(vouch) + " | " + strconv.Itoa(maxVouchPoints) + " |\n\n")
	if isAg {
		b.WriteString("As an agent, its base and vouch points are 0.\n\n")
	} else if f == nil {
		b.WriteString("Without proven facts the person score comes from a username and vouches only, at most 25.\n\n")
	}

	b.WriteString("## Contribution\n\n| Part | Points | Up to |\n|---|---|---|\n")
	for _, g := range contributionGroups {
		b.WriteString("| " + g.label + " | " + groupPoints(cf, g.facts) + " | " + strconv.Itoa(g.max) + " |\n")
	}
	b.WriteString("\n")

	b.WriteString("## Facts\n\n")
	if f == nil {
		b.WriteString("No facts on chain for this wallet yet. If it is in the latest snapshot, the [Vero website](" + siteURL + ") shows its facts and brings them on chain with Adena; anyone can also send `Prove` with its leaf and proof.\n\n")
	} else {
		b.WriteString("From snapshot `" + f.Root[:16] + "`, read at gnoland-1 height " + num(f.Height) + ". [How the scores are made](" + link("formula") + ")\n\n")
		if n := len(snapshots); n > 0 && snapshots[n-1].Height > f.Height {
			b.WriteString("A newer snapshot is posted: anyone can refresh these facts with a proof against it.\n\n")
		}
		b.WriteString("| Fact | Value | Points |\n|---|---|---|\n")
		vals := factValues(f)
		pts := append(append([]int{}, pf...), cf...)
		for i, label := range factLabels {
			value := strconv.Itoa(vals[i])
			if flagKeys[leafKeys[i]] {
				value = yesNo(vals[i] == 1)
			}
			b.WriteString("| " + label + " | " + value + " | " + strconv.Itoa(pts[i]) + " |\n")
		}
		b.WriteString("\n")
	}

	b.WriteString("## Vouches\n\n")
	in := listOf(vouchesIn, addr)
	if len(in) == 0 {
		b.WriteString("No one vouches for this wallet yet.\n\n")
	} else {
		b.WriteString("Vouched for by " + strconv.Itoa(len(in)) + " of at most " + strconv.Itoa(maxVouchers) + ". A vouch counts while its voucher has a base of 50 or more and is not an agent.\n\n")
		b.WriteString("| Voucher | Counts now |\n|---|---|\n")
		for _, from := range in {
			b.WriteString("| " + walletLink(from) + " | " + yesNo(counts(from)) + " |\n")
		}
		b.WriteString("\n")
	}
	if out := listOf(vouchesOut, addr); len(out) > 0 {
		b.WriteString("It vouches for " + strconv.Itoa(len(out)) + " of at most " + strconv.Itoa(maxVouchesOut) + ":\n\n")
		for _, to := range out {
			b.WriteString("- " + walletLink(to) + "\n")
		}
		b.WriteString("\n")
	}
	if !isAg {
		b.WriteString("A wallet with a base of 50 or more vouches for this one with `Vouch`, and takes it back any time with `Unvouch`; the place that frees can be used again 30 days later.\n\n")
		b.WriteString("<gno-form exec=\"Vouch\">\n  <gno-input name=\"target\" placeholder=\"Wallet to vouch for\" value=\"" + a + "\" readonly=\"true\" />\n</gno-form>\n\n")
	}

	if owner, mine := acceptedOwner(addr), claimsOf(addr); owner != "" || len(mine) > 0 {
		b.WriteString("## Agents\n\n")
		if isAg {
			label := ""
			if l := boundLabel(owner, addr); l != "" {
				label = ", labelled " + mdText(l)
			}
			b.WriteString("This wallet is an agent of " + walletLink(owner) + label + ". Either side can end that with `ReleaseAgent`.\n\n")
		} else if owner != "" {
			b.WriteString("This wallet accepts " + walletLink(owner) + " as its owner. It becomes that wallet's agent once that wallet claims it with `ClaimAgent`.\n\n")
		}
		if len(mine) > 0 {
			b.WriteString("Agents it claims:\n\n| Agent | Label | Accepted |\n|---|---|---|\n")
			for _, c := range mine {
				b.WriteString("| " + walletLink(c.Agent) + " | " + mdText(boundLabel(addr, c.Agent)) + " | " + yesNo(acceptedOwner(c.Agent) == addr) + " |\n")
			}
			b.WriteString("\n")
		}
	}

	b.WriteString("## Same key on other chains\n\n| Chain | Address |\n|---|---|\n")
	b.WriteString("| AtomOne | `" + twin(addr, "atone") + "` |\n")
	b.WriteString("| Cosmos Hub | `" + twin(addr, "cosmos") + "` |\n\n")
	b.WriteString("[Back to Vero](" + link("") + ")\n")
	return b.String()
}

// renderFormula describes score.gno and vouch.gno in words. Change them together.
func renderFormula() string {
	return "# How the scores are made\n\n" +
		"Formula version " + FormulaVersion + ". The weights are fixed in this realm's code, so a realm that gates on a score never sees them change. New weights come as a new realm version, and the raw facts stay readable through `FactsOf`.\n\n" +
		"## Person, 0 to 100\n\n" +
		"How costly the wallet would be to fake. Almost every active gno.land wallet is an old airdrop wallet, so what the key does weighs more than how old it is.\n\n" +
		"| Part | Points |\n|---|---|\n" +
		"| In gno.land's genesis airdrop | 12 |\n" +
		"| Same key in AtomOne's genesis airdrop | 10 |\n" +
		"| Same key in the Cosmos Hub's 2021 genesis | 8 |\n" +
		"| Days active on gno.land | 2 a day, up to 20 |\n" +
		"| Realms used on gno.land | 3 each, up to 15 |\n" +
		"| Age on AtomOne | 1 for each 30 days, up to 10 |\n" +
		"| AtomOne proposals voted on | 2 each, up to 10 |\n" +
		"| ATONE staked | 1 for each 30 days, up to 5 |\n" +
		"| A registered username, read live | 10 |\n" +
		"| Vouches | 5 for each voucher that counts, up to 15 |\n\n" +
		"Facts and username make the **base** score. The person score is the base plus vouch points, at most 100. A wallet without proven facts can still reach 25 with a username and vouches: a way in for newcomers, under any bar set at 50. A registered agent scores 0: check its owner instead.\n\n" +
		"## Vouches\n\n" +
		"- A wallet with proven facts, not an agent, with a base of 50 or more vouches for up to 3 wallets with `Vouch(target)`, and takes a vouch back any time with `Unvouch(target)`. The place that frees can be used again 30 days later, so the same vouchers cannot lift one wallet after another past a one-time gate.\n" +
		"- A wallet keeps up to 8 vouchers. When all 8 count, no one else can vouch; when some no longer count, a new vouch takes the place of the oldest of those.\n" +
		"- A vouch counts while its voucher still has a base of 50 or more and is not an agent. This is read live, so a voucher who drops under 50 stops adding points.\n" +
		"- Vouch points never count toward a voucher's own base, so vouches cannot feed each other in a loop.\n" +
		"- No one vouches for itself, and agents neither vouch nor are vouched for.\n\n" +
		"## Contribution, 0 to 100\n\n" +
		"What the wallet built and did for gno.land.\n\n" +
		"| Part | Points |\n|---|---|\n" +
		"| Packages deployed | 5 each, up to 15 |\n" +
		"| Other namespaces importing them | 10 each, up to 30 |\n" +
		"| Wallets using its realms | 5 from 5, 10 from 25, 15 from 100 |\n" +
		"| GovDAO member | 25 |\n" +
		"| gno.land validator | 15 |\n\n" +
		"## Snapshots and proofs\n\n" +
		"- Each snapshot reads every wallet's history up to one gnoland-1 height, and on AtomOne up to that block's time. GovDAO membership, the validator set and package imports are read as they stand when it is built. Its leaves are published, so anyone can check them against the root.\n" +
		"- A proof passes against the newest snapshot or the one before it.\n" +
		"- Facts from an older snapshot never replace facts from a newer one, so no one can roll a wallet back.\n" +
		"- `Check(leaf, index, aunts)` verifies a proof inside another realm's transaction and stores nothing. When newer facts for that wallet are already on chain, it scores those.\n\n" +
		"## What it cannot do\n\n" +
		"It makes faking a person more expensive. It does not prove that one person holds only one wallet, and it labels no one: it shows facts and scores.\n\n" +
		"[Back to Vero](" + link("") + ")\n"
}

func checkForm() string {
	return "<gno-form path=\"check\">\n  <gno-input name=\"addr\" placeholder=\"A g1 address\" />\n</gno-form>\n"
}

func groupPoints(points []int, idx []int) string {
	if points == nil {
		return "no facts yet"
	}
	n := 0
	for _, i := range idx {
		n += points[i]
	}
	return strconv.Itoa(n)
}

// queryValue reads one key from a form's query string. Only plain values matter here
// (an address), so nothing is unescaped.
func queryValue(query, key string) string {
	for _, kv := range strings.Split(query, "&") {
		if strings.HasPrefix(kv, key+"=") {
			return kv[len(key)+1:]
		}
	}
	return ""
}

// plainName is the wallet's username when it is a plain name, else "": names come from
// r/sys/users, whose rules may change, so nothing else reaches a link or a page.
func plainName(addr address) string {
	u := users.ResolveAddress(addr)
	if u == nil {
		return ""
	}
	name := u.Name()
	if len(name) == 0 || len(name) > 64 {
		return ""
	}
	for _, r := range name {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '_' || r == '-') {
			return ""
		}
	}
	return name
}

// mdText escapes every character that markdown or HTML could read as markup.
func mdText(s string) string {
	var b strings.Builder
	for _, r := range s {
		if strings.ContainsRune("\\`*_{}[]()<>#+-.!|~&\"'", r) {
			b.WriteByte('\\')
		}
		b.WriteRune(r)
	}
	return b.String()
}

// inputsLink shows the published leaves: a link for https, plain code for anything else.
// The link passed plainLink when it was posted, so it has no spaces, quotes or brackets.
func inputsLink(s string) string {
	if strings.HasPrefix(s, "https://") {
		return "[" + mdText(s) + "](" + s + ")"
	}
	return "`" + s + "`"
}

func walletLink(addr address) string {
	return "[" + addr.String() + "](" + link(addr.String()) + ")"
}

// twin is the same key's address on another Cosmos-style chain: the same 20 bytes.
func twin(addr address, hrp string) string {
	_, raw, err := bech32.DecodeToBase256(addr.String())
	if err != nil {
		return ""
	}
	out, err := bech32.EncodeFromBase256(hrp, raw)
	if err != nil {
		return ""
	}
	return out
}

// The project's own public pages, the only outside links here: the website checks any
// wallet and builds its proof, and the code is public.
const (
	siteURL = "https://abcharlieeth.github.io/vero/"
	codeURL = "https://github.com/ABCharlieEth/vero"
)

// num writes a count or a height with thousands separators, like 2,118,800.
func num(n int64) string {
	s := strconv.FormatInt(n, 10)
	for i := len(s) - 3; i > 0 && s[i-1] != '-'; i -= 3 {
		s = s[:i] + "," + s[i:]
	}
	return s
}

// pagePath is this realm's path as gnoweb serves it, like /r/nym-veroscore001/oracle.
func pagePath() string {
	return strings.TrimPrefix(selfPath, "gno.land")
}

func link(sub string) string {
	if sub == "" {
		return pagePath()
	}
	return pagePath() + ":" + sub
}

func plural(n int, word string) string {
	if n == 1 {
		return word
	}
	return word + "s"
}

func yesNo(v bool) string {
	if v {
		return "yes"
	}
	return "no"
}
