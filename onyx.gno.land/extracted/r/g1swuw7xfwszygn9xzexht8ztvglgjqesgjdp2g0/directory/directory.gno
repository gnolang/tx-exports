// Package directory is an on-chain registry of Gno.land realms and packages
// indexed by package path, emitting typed events via the Cask wire package.
package directory

import (
	"chain/runtime"
	"strconv"
	"strings"

	"gno.land/p/g1swuw7xfwszygn9xzexht8ztvglgjqesgjdp2g0/wire"
	"gno.land/p/nt/avl/v0"
)

// RealmEntry describes a registered realm or package in the Cask directory.
type RealmEntry struct {
	PkgPath         string
	Name            string
	Category        string
	Version         string
	RepoURL         string
	EventsJSON      string
	Owner           address
	Verified        bool
	VerifyHash      string
	UpdatedAtHeight int64
}

var (
	admin  address
	realms avl.Tree // pkgPath -> *RealmEntry
)

func init(cur realm) {
	admin = cur.Previous().Address()
}

// Admin returns the current directory administrator address.
func Admin() address {
	return admin
}

// WireSchema returns the wire event schema descriptor for this directory realm.
func WireSchema() string {
	return wire.SchemaJSON(
		"0.1.0",
		wire.Event(
			"RealmRegistered",
			wire.Field("pkgPath", "string"),
			wire.Field("name", "string"),
			wire.Field("category", "string"),
			wire.Field("version", "string"),
			wire.Field("owner", "address"),
		),
		wire.Event(
			"RealmUpdated",
			wire.Field("pkgPath", "string"),
			wire.Field("name", "string"),
			wire.Field("category", "string"),
			wire.Field("version", "string"),
			wire.Field("owner", "address"),
		),
		wire.Event(
			"RealmSchemaUpdated",
			wire.Field("pkgPath", "string"),
			wire.Field("version", "string"),
			wire.Field("owner", "address"),
		),
		wire.Event(
			"RealmVerified",
			wire.Field("pkgPath", "string"),
			wire.Field("verified", "bool"),
			wire.Field("verifyHash", "string"),
		),
		wire.Event(
			"RealmRemoved",
			wire.Field("pkgPath", "string"),
			wire.Field("removedBy", "address"),
		),
		wire.Event(
			"AdminTransferred",
			wire.Field("from", "address"),
			wire.Field("to", "address"),
		),
	)
}

// Register creates or updates a realm entry in the directory.
// Existing entries can only be updated by their Owner or the directory Admin.
func Register(cur realm, pkgPath, name, category, version, repoURL, eventsJSON string) {
	pkgPath = strings.TrimSpace(pkgPath)
	name = strings.TrimSpace(name)
	category = normalizeCategory(category)
	version = strings.TrimSpace(version)
	repoURL = strings.TrimSpace(repoURL)
	eventsJSON = strings.TrimSpace(eventsJSON)

	validatePkgPath(pkgPath)
	if name == "" {
		panic("directory: name cannot be empty")
	}
	if len(name) > 80 {
		panic("directory: name exceeds 80 chars")
	}
	if version == "" {
		version = "0.1.0"
	}

	caller := cur.Previous().Address()
	height := runtime.ChainHeight()

	if existingRaw := realms.Get(pkgPath); existingRaw != nil {
		existing := existingRaw.(*RealmEntry)
		if caller != existing.Owner && caller != admin {
			panic("directory: unauthorized to update existing entry")
		}
		existing.Name = name
		existing.Category = category
		existing.Version = version
		existing.RepoURL = repoURL
		existing.EventsJSON = eventsJSON
		existing.UpdatedAtHeight = height

		wire.Emit(
			"RealmUpdated",
			wire.Str("pkgPath", pkgPath),
			wire.Str("name", name),
			wire.Str("category", category),
			wire.Str("version", version),
			wire.Addr("owner", existing.Owner),
		)
		return
	}

	entry := &RealmEntry{
		PkgPath:         pkgPath,
		Name:            name,
		Category:        category,
		Version:         version,
		RepoURL:         repoURL,
		EventsJSON:      eventsJSON,
		Owner:           caller,
		Verified:        false,
		VerifyHash:      "",
		UpdatedAtHeight: height,
	}
	realms.Set(pkgPath, entry)

	wire.Emit(
		"RealmRegistered",
		wire.Str("pkgPath", pkgPath),
		wire.Str("name", name),
		wire.Str("category", category),
		wire.Str("version", version),
		wire.Addr("owner", caller),
	)
}

// UpdateEvents updates the version and eventsJSON schema for an existing entry.
func UpdateEvents(cur realm, pkgPath, version, eventsJSON string) {
	pkgPath = strings.TrimSpace(pkgPath)
	entry := mustGetEntry(pkgPath)
	caller := cur.Previous().Address()
	if caller != entry.Owner && caller != admin {
		panic("directory: unauthorized to update entry schema")
	}

	if v := strings.TrimSpace(version); v != "" {
		entry.Version = v
	}
	entry.EventsJSON = strings.TrimSpace(eventsJSON)
	entry.UpdatedAtHeight = runtime.ChainHeight()

	wire.Emit(
		"RealmSchemaUpdated",
		wire.Str("pkgPath", pkgPath),
		wire.Str("version", entry.Version),
		wire.Addr("owner", caller),
	)
}

// SetVerified sets verification status and an optional build/source hash (admin only).
func SetVerified(cur realm, pkgPath string, verified bool, verifyHash string) {
	caller := cur.Previous().Address()
	if caller != admin {
		panic("directory: admin only")
	}

	pkgPath = strings.TrimSpace(pkgPath)
	entry := mustGetEntry(pkgPath)
	entry.Verified = verified
	entry.VerifyHash = strings.TrimSpace(verifyHash)
	entry.UpdatedAtHeight = runtime.ChainHeight()

	wire.Emit(
		"RealmVerified",
		wire.Str("pkgPath", pkgPath),
		wire.Bool("verified", verified),
		wire.Str("verifyHash", entry.VerifyHash),
	)
}

// Remove deletes a registered entry (Owner or Admin only).
func Remove(cur realm, pkgPath string) {
	pkgPath = strings.TrimSpace(pkgPath)
	entry := mustGetEntry(pkgPath)
	caller := cur.Previous().Address()
	if caller != entry.Owner && caller != admin {
		panic("directory: unauthorized to remove entry")
	}

	realms.Remove(pkgPath)

	wire.Emit(
		"RealmRemoved",
		wire.Str("pkgPath", pkgPath),
		wire.Addr("removedBy", caller),
	)
}

// TransferAdmin transfers directory admin rights to newAdmin (admin only).
func TransferAdmin(cur realm, newAdmin address) {
	caller := cur.Previous().Address()
	if caller != admin {
		panic("directory: admin only")
	}
	if !newAdmin.IsValid() {
		panic("directory: invalid newAdmin address")
	}
	prev := admin
	admin = newAdmin

	wire.Emit(
		"AdminTransferred",
		wire.Addr("from", prev),
		wire.Addr("to", newAdmin),
	)
}

// Count returns the total number of registered realms.
func Count() int {
	return realms.Size()
}

// Has reports whether pkgPath is registered in the directory.
func Has(pkgPath string) bool {
	return realms.Has(strings.TrimSpace(pkgPath))
}

// Get returns a copy of the RealmEntry for pkgPath or panics if not found.
func Get(pkgPath string) RealmEntry {
	entry := mustGetEntry(strings.TrimSpace(pkgPath))
	return *entry
}

// List returns up to limit entries starting at offset, ordered by pkgPath.
func List(offset, limit int) []RealmEntry {
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 100 {
		limit = 50
	}

	out := make([]RealmEntry, 0)
	realms.IterateByOffset(offset, limit, func(_ string, val any) bool {
		out = append(out, *val.(*RealmEntry))
		return false
	})
	return out
}

// ListByCategory returns up to limit entries matching category starting at offset.
func ListByCategory(category string, offset, limit int) []RealmEntry {
	cat := normalizeCategory(category)
	if offset < 0 {
		offset = 0
	}
	if limit <= 0 || limit > 100 {
		limit = 50
	}

	out := make([]RealmEntry, 0)
	matched := 0
	realms.Iterate("", "", func(_ string, val any) bool {
		entry := val.(*RealmEntry)
		if entry.Category != cat {
			return false
		}
		if matched < offset {
			matched++
			return false
		}
		out = append(out, *entry)
		matched++
		return len(out) >= limit
	})
	return out
}

// Render returns a gnoweb-friendly Markdown view of the directory or a single entry.
// Supported paths:
//   - ""            : full directory table
//   - "cat/<name>"  : filtered by category
//   - "pkg/<path>"  : detailed entry view including EventsJSON
func Render(path string) string {
	path = strings.TrimSpace(path)
	if strings.HasPrefix(path, "pkg/") {
		pkgPath := strings.TrimPrefix(path, "pkg/")
		return renderDetail(pkgPath)
	}

	filterCat := ""
	if strings.HasPrefix(path, "cat/") {
		filterCat = normalizeCategory(strings.TrimPrefix(path, "cat/"))
	}

	var b strings.Builder
	b.WriteString("# Cask Realm Directory\n\n")
	b.WriteString("On-chain schema & event registry for Gno.land realms (`")
	b.WriteString(strconv.Itoa(realms.Size()))
	b.WriteString("` registered).\n\n")

	if filterCat != "" {
		b.WriteString("**Filter:** `")
		b.WriteString(filterCat)
		b.WriteString("` · [All Realms](/r/g1swuw7xfwszygn9xzexht8ztvglgjqesgjdp2g0/directory)\n\n")
	} else {
		b.WriteString("Categories: ")
		cats := []string{"defi", "gaming", "dao", "social", "tooling", "other"}
		for i, c := range cats {
			if i > 0 {
				b.WriteString(" · ")
			}
			b.WriteString("[")
			b.WriteString(c)
			b.WriteString("](/r/g1swuw7xfwszygn9xzexht8ztvglgjqesgjdp2g0/directory:cat/")
			b.WriteString(c)
			b.WriteString(")")
		}
		b.WriteString("\n\n")
	}

	b.WriteString("| Realm | Name | Category | Version | Verified | Owner |\n")
	b.WriteString("| --- | --- | --- | --- | --- | --- |\n")

	shown := 0
	realms.Iterate("", "", func(_ string, val any) bool {
		e := val.(*RealmEntry)
		if filterCat != "" && e.Category != filterCat {
			return false
		}
		shown++
		verifiedBadge := "No"
		if e.Verified {
			verifiedBadge = "Verified"
		}
		b.WriteString("| [`")
		b.WriteString(e.PkgPath)
		b.WriteString("`](/r/g1swuw7xfwszygn9xzexht8ztvglgjqesgjdp2g0/directory:pkg/")
		b.WriteString(e.PkgPath)
		b.WriteString(") | ")
		b.WriteString(sanitizeCell(e.Name))
		b.WriteString(" | ")
		b.WriteString(e.Category)
		b.WriteString(" | `")
		b.WriteString(sanitizeCell(e.Version))
		b.WriteString("` | ")
		b.WriteString(verifiedBadge)
		b.WriteString(" | `")
		b.WriteString(shortAddr(e.Owner))
		b.WriteString("` |\n")
		return false
	})

	if shown == 0 {
		b.WriteString("| _No realms registered yet_ | - | - | - | - | - |\n")
	}

	b.WriteString("\n---\n")
	b.WriteString("Generate a typed TypeScript SDK for any realm:\n\n")
	b.WriteString("```bash\ncask gen <pkgPath>\n```\n")
	return b.String()
}

func renderDetail(pkgPath string) string {
	raw := realms.Get(strings.TrimSpace(pkgPath))
	if raw == nil {
		return "# Realm Not Found\n\n`" + pkgPath + "` is not registered.\n\n[Back to Directory](/r/g1swuw7xfwszygn9xzexht8ztvglgjqesgjdp2g0/directory)\n"
	}
	e := raw.(*RealmEntry)

	var b strings.Builder
	b.WriteString("# ")
	b.WriteString(e.Name)
	b.WriteString("\n\n")
	b.WriteString("- **Package Path:** `")
	b.WriteString(e.PkgPath)
	b.WriteString("`\n")
	b.WriteString("- **Category:** `")
	b.WriteString(e.Category)
	b.WriteString("`\n")
	b.WriteString("- **Version:** `")
	b.WriteString(e.Version)
	b.WriteString("`\n")
	b.WriteString("- **Owner:** `")
	b.WriteString(e.Owner.String())
	b.WriteString("`\n")
	b.WriteString("- **Verified:** `")
	b.WriteString(strconv.FormatBool(e.Verified))
	b.WriteString("`\n")
	if e.VerifyHash != "" {
		b.WriteString("- **Verify Hash:** `")
		b.WriteString(e.VerifyHash)
		b.WriteString("`\n")
	}
	if e.RepoURL != "" {
		b.WriteString("- **Repository:** ")
		b.WriteString(e.RepoURL)
		b.WriteString("\n")
	}
	b.WriteString("- **Updated Height:** `")
	b.WriteString(strconv.FormatInt(e.UpdatedAtHeight, 10))
	b.WriteString("`\n\n")

	b.WriteString("## SDK Codegen\n\n```bash\ncask gen ")
	b.WriteString(e.PkgPath)
	b.WriteString("\n```\n")

	if e.EventsJSON != "" {
		b.WriteString("\n## Events Schema\n\n```json\n")
		b.WriteString(e.EventsJSON)
		b.WriteString("\n```\n")
	}

	b.WriteString("\n[Back to Directory](/r/g1swuw7xfwszygn9xzexht8ztvglgjqesgjdp2g0/directory)\n")
	return b.String()
}

func mustGetEntry(pkgPath string) *RealmEntry {
	if pkgPath == "" {
		panic("directory: pkgPath cannot be empty")
	}
	raw := realms.Get(pkgPath)
	if raw == nil {
		panic("directory: realm not found: " + pkgPath)
	}
	return raw.(*RealmEntry)
}

func validatePkgPath(pkgPath string) {
	if pkgPath == "" {
		panic("directory: pkgPath cannot be empty")
	}
	if strings.ContainsAny(pkgPath, " \t\r\n") {
		panic("directory: pkgPath cannot contain whitespace")
	}
	if !strings.HasPrefix(pkgPath, "gno.land/r/") && !strings.HasPrefix(pkgPath, "gno.land/p/") {
		panic("directory: pkgPath must start with gno.land/r/ or gno.land/p/")
	}
}

func normalizeCategory(cat string) string {
	c := strings.ToLower(strings.TrimSpace(cat))
	switch c {
	case "defi", "gaming", "dao", "social", "tooling", "other":
		return c
	case "":
		return "other"
	default:
		return "other"
	}
}

func sanitizeCell(s string) string {
	s = strings.ReplaceAll(s, "|", "\\|")
	s = strings.ReplaceAll(s, "\n", " ")
	return strings.ReplaceAll(s, "\r", "")
}

func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 14 {
		return s
	}
	return s[:8] + "..." + s[len(s)-4:]
}
