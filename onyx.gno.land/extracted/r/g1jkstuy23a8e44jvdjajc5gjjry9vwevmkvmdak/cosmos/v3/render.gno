package cosmos

import (
	"strconv"
	"strings"
)

// Render serves the registry on gnoweb:
//
//	""                                   what Cosmos is, the newest release per platform, the dApp shelf
//	"releases"                           every published installer, revoked ones included
//	"release/<version>"                  one version on every platform
//	"verify/<version>/<platform>/<sha>"  the verdict for a downloaded installer's SHA-256
//	"dapps"                              the dApp shelf
func Render(path string) string {
	clean := strings.Trim(path, "/")
	switch {
	case clean == "":
		return renderHome()
	case clean == "releases":
		return renderReleases("All Cosmos releases", releaseOrder)
	case strings.HasPrefix(clean, "release/"):
		v := strings.TrimPrefix(clean, "release/")
		keys := []string{}
		for _, k := range releaseOrder {
			if strings.HasPrefix(k, v+"/") {
				keys = append(keys, k)
			}
		}
		if len(keys) == 0 {
			return "# Cosmos " + escape(v) + "\n\nNo release with that version is published.\n"
		}
		return renderReleases("Cosmos "+escape(v), keys)
	case strings.HasPrefix(clean, "verify/"):
		parts := strings.Split(strings.TrimPrefix(clean, "verify/"), "/")
		if len(parts) != 3 {
			return "# Verify a download\n\nUse `verify/<version>/<platform>/<sha256>`, for example `verify/0.3.2/windows-x64/<the installer's SHA-256>`.\n"
		}
		return renderVerify(parts[0], parts[1], parts[2])
	case clean == "dapps":
		return renderDapps()
	}
	return "# Not found\n\nTry the [home page](/r/g1jkstuy23a8e44jvdjajc5gjjry9vwevmkvmdak/cosmos/v3).\n"
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Cosmos Browser (1 Cm)\n\n")
	b.WriteString("A private, fast desktop browser by Arobi. Trackers are blocked before they load, Chrome extensions work, ")
	b.WriteString("and the **Adena** gno.land wallet comes ready on first start, so gno.land dApps work out of the box.\n\n")
	b.WriteString("The browser is proprietary and closed source. This realm holds only what you need to check a download ")
	b.WriteString("yourself: every release's size, SHA-256 and signer, recorded on gno.land and never changed after publishing.\n\n")
	b.WriteString("## Newest release per platform\n\n")
	b.WriteString("| Platform | Version | Size | SHA-256 | Download |\n| --- | --- | --- | --- | --- |\n")
	shown := 0
	for _, p := range platforms {
		v := LatestVersion(p)
		if v == "" {
			continue
		}
		r := mustRelease(v, p)
		b.WriteString("| " + p + " | " + r.Version + " | " + strconv.FormatInt(r.SizeBytes, 10) + " B | `" + r.SHA256 + "` | [installer](" + r.URL + ") |\n")
		shown++
	}
	if shown == 0 {
		b.WriteString("| - | none published yet | | | |\n")
	}
	b.WriteString("\n## Check your download\n\n")
	b.WriteString("1. Compute the installer's SHA-256 (`certutil -hashfile <file> SHA256` on Windows, `sha256sum <file>` on Linux).\n")
	b.WriteString("2. Open `verify/<version>/<platform>/<sha256>` on this realm, or call `Verify(version, platform, sha256)`.\n")
	b.WriteString("3. `VERIFIED` means it is the published installer. `MISMATCH` or `REVOKED`: do not run it.\n\n")
	b.WriteString("[All releases](/r/g1jkstuy23a8e44jvdjajc5gjjry9vwevmkvmdak/cosmos/v3:releases) · [dApps that run in Cosmos](/r/g1jkstuy23a8e44jvdjajc5gjjry9vwevmkvmdak/cosmos/v3:dapps)\n\n")
	if len(dappOrder) > 0 {
		b.WriteString("## gno.land dApps on the shelf\n\n")
		b.WriteString(dappList())
	}
	b.WriteString("\n---\nOperator: `" + operator.String() + "` · releases published: " + strconv.Itoa(len(releaseOrder)) + "\n")
	return b.String()
}

func renderReleases(title string, keys []string) string {
	var b strings.Builder
	b.WriteString("# " + title + "\n\n")
	if len(keys) == 0 {
		b.WriteString("None published yet.\n")
		return b.String()
	}
	b.WriteString("| Version | Platform | Size | SHA-256 | Signer | Height | Status |\n| --- | --- | --- | --- | --- | --- | --- |\n")
	for i := len(keys) - 1; i >= 0; i-- {
		v := releases.Get(keys[i])
		r := v.(*Release)
		status := "valid"
		if r.Revoked {
			status = "REVOKED at " + strconv.FormatInt(r.RevokedAt, 10) + ": " + escape(r.Reason)
		}
		signer := r.SignerFP
		if signer == "" {
			signer = "-"
		}
		b.WriteString("| [" + r.Version + "](" + r.URL + ") | " + r.Platform + " | " + strconv.FormatInt(r.SizeBytes, 10) +
			" B | `" + r.SHA256 + "` | `" + signer + "` | " + strconv.FormatInt(r.Height, 10) + " | " + status + " |\n")
	}
	return b.String()
}

func renderVerify(version, platform, sha string) string {
	verdict := Verify(version, platform, sha)
	var b strings.Builder
	b.WriteString("# " + verdict + "\n\n")
	b.WriteString("Cosmos " + escape(version) + " for " + escape(platform) + ", SHA-256 `" + escape(sha) + "`.\n\n")
	switch verdict {
	case VerdictVerified:
		b.WriteString("This is the installer Arobi published on gno.land.\n")
	case VerdictMismatch:
		b.WriteString("This is NOT the published installer. Do not run it. The published SHA-256 is `" + ReleaseSHA256(version, platform) + "`.\n")
	case VerdictRevoked:
		r := mustRelease(version, platform)
		b.WriteString("This installer was revoked at height " + strconv.FormatInt(r.RevokedAt, 10) + ": " + escape(r.Reason) + ". Do not run it.\n")
	default:
		b.WriteString("No release with that version and platform is published here.\n")
	}
	return b.String()
}

func renderDapps() string {
	var b strings.Builder
	b.WriteString("# gno.land dApps that run in Cosmos\n\n")
	b.WriteString("Cosmos ships with the Adena wallet ready, so these open and sign without installing anything else.\n\n")
	if len(dappOrder) == 0 {
		b.WriteString("The shelf is empty.\n")
		return b.String()
	}
	b.WriteString(dappList())
	return b.String()
}

func dappList() string {
	var b strings.Builder
	for _, slug := range dappOrder {
		v := dapps.Get(slug)
		d := v.(*Dapp)
		b.WriteString("- **[" + escape(d.Name) + "](" + d.URL + ")**")
		if d.Path != "" {
			b.WriteString(" · `" + d.Path + "`")
		}
		if d.About != "" {
			b.WriteString(": " + escape(d.About))
		}
		b.WriteString("\n")
	}
	return b.String()
}

// escape keeps caller text from opening markdown links, images or HTML in the rendered page.
func escape(s string) string {
	r := strings.NewReplacer("[", "\\[", "]", "\\]", "(", "\\(", ")", "\\)", "<", "&lt;", ">", "&gt;", "`", "'", "|", "\\|", "\n", " ")
	return r.Replace(s)
}
