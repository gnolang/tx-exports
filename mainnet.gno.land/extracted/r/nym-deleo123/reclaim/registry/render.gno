package registry

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/nym-deleo123/reclaim/size"
)

func runtimeHeight() int64 { return runtime.ChainHeight() }

// Render serves:
//
//	""                 registered realms
//	"realm/{pkgpath}"  one realm: terms, terms history, reclaim link
func Render(path string) string {
	if strings.HasPrefix(path, "realm/") {
		return renderRealm(strings.TrimPrefix(path, "realm/"))
	}
	return renderHome()
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Reclaim registry\n\n")
	b.WriteString("Realms listed here promise, on-chain, how they treat the storage deposits you pay. ")
	b.WriteString("Each one lets you take your data back and get your GNOT refunded.\n\n")
	realms, reclaims, records, bytes := Stats()
	b.WriteString("| Registered realms | Reclaims | Records released | Est. bytes released |\n|---|---|---|---|\n")
	b.WriteString("| " + strconv.Itoa(realms) + " | " + strconv.Itoa(reclaims) + " | " + strconv.Itoa(records) +
		" | " + size.FormatBytes(bytes) + " |\n\n")
	b.WriteString("_Byte figures are estimates reported by each realm's Reclaim package._\n\n")

	if entries.Size() == 0 {
		b.WriteString("_No realms registered yet._\n")
		return b.String()
	}
	b.WriteString("| Realm | Terms | Fair? | Reclaim |\n|---|---|---|---|\n")
	i := 0
	entries.Iterate("", "", func(path string, v any) bool {
		i++
		e := v.(*Entry)
		t := e.CurrentTerms()
		fair := "⚠"
		if t.IsFair() {
			fair = "✓"
		}
		b.WriteString("| [" + escape(e.Name) + "](/" + webPath(path) + ") · [details](/" + webPath(selfPath()) + ":realm/" + path + ")" +
			" | " + escape(t.Summary()) +
			" | " + fair +
			" | [Reclaim mine](/" + webPath(selfPath()) + "$help&func=ReclaimFrom&realmPath=" + path + "&max=50) |\n")
		return i >= MaxListed
	})
	b.WriteString("\nReclaim from everything at once at the Reclaim web app, or call `ReclaimMany`.\n")
	return b.String()
}

func renderRealm(path string) string {
	v := entries.Get(path)
	ok := v != nil
	if !ok {
		return "# Not registered\n\n`" + escape(path) + "` has not registered with Reclaim.\n"
	}
	e := v.(*Entry)
	var b strings.Builder
	b.WriteString("# " + escape(e.Name) + "\n\n")
	b.WriteString("`" + path + "`\n\n")
	if e.Description != "" {
		b.WriteString(escape(e.Description) + "\n\n")
	}
	b.WriteString(e.CurrentTerms().Card() + "\n")
	b.WriteString("[Reclaim my deposit from this realm](/" + webPath(selfPath()) + "$help&func=ReclaimFrom&realmPath=" + path + "&max=50)\n\n")
	b.WriteString("## Activity\n\n")
	b.WriteString("- Registered at block " + strconv.FormatInt(e.RegisteredHeight, 10) + "\n")
	b.WriteString("- Reclaims through the registry: " + strconv.Itoa(e.Reclaims) + "\n")
	b.WriteString("- Records released: " + strconv.Itoa(e.ReclaimedRecords) + " (≈ " + size.FormatBytes(e.ReclaimedBytes) + ", estimated)\n\n")
	b.WriteString("## Terms history\n\n")
	for i := len(e.Terms) - 1; i >= 0; i-- {
		t := e.Terms[i]
		b.WriteString("- v" + strconv.Itoa(t.Version) + ": " + escape(t.Summary()) + "\n")
	}
	b.WriteString("\n_Records keep the terms version they were written under. A realm cannot change the rules for data you already wrote._\n")
	return b.String()
}

// SelfPath is this realm's package path (rewritten by scripts/set-namespace.sh).
const SelfPath = "gno.land/r/nym-deleo123/reclaim/registry"

func selfPath() string { return SelfPath }

// webPath turns "gno.land/r/x" into "r/x" for gnoweb links.
func webPath(pkgPath string) string {
	if i := strings.Index(pkgPath, "/"); i >= 0 {
		return pkgPath[i+1:]
	}
	return pkgPath
}

func escape(s string) string {
	r := strings.NewReplacer("|", "\\|", "[", "\\[", "]", "\\]", "<", "&lt;", "\n", " ")
	return r.Replace(s)
}
