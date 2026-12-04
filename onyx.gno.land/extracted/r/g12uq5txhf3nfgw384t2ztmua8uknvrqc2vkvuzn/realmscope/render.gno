// Render is the gnoweb page for RealmScope. It is Markdown, rendered by
// gnoweb on the realm's page. Realm descriptions and finding titles /
// details are free text supplied by users, so Render passes them through
// sanitize() (backticks, brackets, newlines stripped) before printing —
// stored values are unchanged, only the display is neutralised.
package realmscope

// Render shows the registry dashboard: curator, registered realms with
// scores, findings per realm, and the gnokey commands to use it.
func Render(path string) string {
	s := "# RealmScope\n\n"
	s += "An on-chain registry of Gno.land realms and the pattern-based findings recorded against them. A score of 100 means no findings; each finding deducts by severity (Critical -50, High -25, Medium -10, Low -3, Info -0, floor 0).\n\n"

	if !curatorSet {
		s += "> **Not claimed yet.** The deployer must call `ClaimCurator` first — until then nobody can record findings.\n\n"
	} else {
		s += "Curator: `" + curator.String() + "`\n\n"
	}

	s += "## Registered realms (" + itoa64(int64(len(realms))) + ")\n\n"
	if len(realms) == 0 {
		s += "None yet. Register one with `RegisterRealm` (see below).\n\n"
	} else {
		s += "| Realm | Score | Findings |\n| --- | --- | --- |\n"
		for _, r := range realms {
			s += "| `" + sanitize(r.Path) + "` | " + itoa64(r.Score) + " | " + itoa64(r.FindingCount) + " |\n"
		}
		s += "\n"
	}

	for _, r := range realms {
		s += "### " + sanitize(r.Path) + "\n\n"
		s += "Owner (as registered): `" + r.Owner.String() + "` — registered at height " + itoa64(r.RegisteredAt) + " — score **" + itoa64(r.Score) + "**\n\n"
		if r.Description != "" {
			s += sanitize(r.Description) + "\n\n"
		}
		found := false
		for _, f := range findings {
			if f.Realm != r.Path {
				continue
			}
			if !found {
				s += "| Severity | Finding |\n| --- | --- |\n"
				found = true
			}
			s += "| " + sanitize(f.Severity) + " | **" + sanitize(f.Title) + "** — " + sanitize(f.Detail) + " |\n"
		}
		if !found {
			s += "No findings recorded.\n\n"
		} else {
			s += "\n"
		}
	}

	s += "## How to use it\n\n"
	s += "Deploy path: `" + pkgPath + "`\n\n"
	s += "```\n"
	s += "# Claim curatorship (once, right after deploy)\n"
	s += "gnokey maketx call -pkgpath \"" + pkgPath + "\" -func ClaimCurator -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n\n"
	s += "# Register a realm (anyone)\n"
	s += "gnokey maketx call -pkgpath \"" + pkgPath + "\" -func RegisterRealm -args gno.land/r/<addr>/<name> -args <owner-g1> -args \"<description>\" -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n\n"
	s += "# Record a finding (curator only) — use the output of scripts/scan.py\n"
	s += "gnokey maketx call -pkgpath \"" + pkgPath + "\" -func AddFinding -args gno.land/r/<addr>/<name> -args High -args \"<title>\" -args \"<detail>\" -gas-fee 5000ugnot -gas-wanted 5000000 -chainid onyx-1 -remote https://rpc.onyx.testnets.gno.land:443 <key>\n"
	s += "```\n\n"
	s += "Honest limits: a realm cannot read another realm's source on-chain, so findings here come from the off-chain scanner (`scripts/scan.py`) or a human — and every finding is a pattern-based hypothesis, not a confirmed bug. The registry is not an authority: anyone can register any path, and the recorded owner is whatever the registrant claimed. Verify before you trust a score.\n"
	return s
}
