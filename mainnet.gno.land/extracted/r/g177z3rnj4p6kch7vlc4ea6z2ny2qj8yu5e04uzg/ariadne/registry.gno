package ariadne

import (
	"chain"
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Trees that hold the registry. Keys are always full import paths or
// family bases; values are *Package / *Family / *avl.Tree.
var (
	packages   = avl.NewTree() // path -> *Package
	importedBy = avl.NewTree() // path -> *avl.Tree (set of importer paths, value = true)
	families   = avl.NewTree() // family base -> *Family

	ownerAddr       address
	indexerAddr     address
	totalPackages   int64
	totalLinks      int64
	lastSyncedBlock int64
)

const (
	maxImports        = 64
	maxImportPathLen  = 256
	maxPackagePathLen = 256
	kindPackage       = "package"
	kindRealm         = "realm"
	pathPrefix        = "gno.land/"
)

// init captures the deploying user as the realm owner. The owner is the
// only principal that may set the indexer, so Ariadne's trust root is
// the address that sent the addpkg transaction.
//
// If init is reached without a user crossing frame (which should never
// happen on a normal addpkg), the owner stays zero and SetIndexer will
// refuse every caller, which fails safe.
func init(cur realm) {
	prev := cur.Previous()
	if prev.IsUserCall() {
		ownerAddr = prev.Address()
	}
}

// Owner returns the realm owner address.
func Owner() address { return ownerAddr }

// Indexer returns the currently authorized indexer address, or the zero
// address if no indexer has been set.
func Indexer() address { return indexerAddr }

// LastSyncedBlock returns the greatest block height the indexer has
// reported as synced.
func LastSyncedBlock() int64 { return lastSyncedBlock }

// SetIndexer authorizes addr as the single writer for Upsert /
// SetSyncedBlock. Only the owner may call it. Passing the zero address
// is accepted and effectively locks writes until a new indexer is set.
func SetIndexer(cur realm, addr address) {
	if !cur.IsCurrent() {
		panic("ariadne: realm context mismatch")
	}
	if cur.Previous().Address() != ownerAddr {
		panic("ariadne: not owner")
	}
	prev := indexerAddr
	indexerAddr = addr
	chain.Emit("IndexerChanged", "from", prev.String(), "to", addr.String())
}

// SetSyncedBlock records the crawler's high-water mark. Only the
// authorized indexer may call it; the value is monotonic (older heights
// are ignored silently so a reordered retry doesn't walk the number
// back).
func SetSyncedBlock(cur realm, h int64) {
	assertIndexer(cur)
	if h > lastSyncedBlock {
		lastSyncedBlock = h
	}
}

// Upsert writes or replaces the record for a single package. Only the
// indexer may call it. Arguments are strings/int64 because `gnokey
// maketx call` can only pass primitive types.
//
//	path        — full path, must start with "gno.land/"
//	kind        — "package" or "realm"
//	importsCSV  — comma-separated full import paths; empty string means
//	              "no imports". Whitespace around items is trimmed.
//	deployer    — the deploying address as a string ("" allowed)
//	block       — the deploy height
//
// Upsert is idempotent: re-upserting the same path replaces the stored
// Imports list, removes stale importedBy edges, adds the new ones, and
// keeps totalLinks correct. The family's version list is updated when
// the path carries a /vN suffix.
func Upsert(cur realm, path, kind, importsCSV, deployer string, block int64) {
	assertIndexer(cur)

	// --- validate inputs --------------------------------------------------
	if path == "" || len(path) > maxPackagePathLen {
		panic("ariadne: invalid path length")
	}
	if !strings.HasPrefix(path, pathPrefix) {
		panic("ariadne: path must start with gno.land/")
	}
	if kind != kindPackage && kind != kindRealm {
		panic("ariadne: kind must be \"package\" or \"realm\"")
	}
	imports := parseImports(importsCSV) // panics on validation failure

	// deployer may be "" (unknown); otherwise must be a valid address
	var depAddr address
	if deployer != "" {
		depAddr = address(deployer)
		if !depAddr.IsValid() {
			panic("ariadne: invalid deployer address")
		}
	}

	// --- diff against existing record ------------------------------------
	family, version := parseVersion(path)

	var oldImports []string
	if existing, ok := getPackage(path); ok {
		oldImports = existing.Imports
	} else {
		totalPackages++
	}

	// Remove stale edges before adding new ones; this keeps importedBy in
	// sync even when a package drops an import between two upserts.
	for _, imp := range oldImports {
		removeEdge(imp, path)
	}
	for _, imp := range imports {
		addEdge(imp, path)
	}
	totalLinks += int64(len(imports) - len(oldImports))

	// --- store the package record ----------------------------------------
	packages.Set(path, &Package{
		Path:     path,
		Kind:     kind,
		Family:   family,
		Version:  version,
		Imports:  imports,
		Deployer: depAddr,
		Block:    block,
	})

	// --- update the family if this is a versioned path --------------------
	if version >= 0 {
		updateFamily(family, version, block)
	}

	chain.Emit("PackageUpserted",
		"path", path,
		"kind", kind,
		"family", family,
		"imports", intToStr(len(imports)),
		"block", intToStr64(block),
	)
}

// parseImports splits the CSV, trims spaces, and validates each entry.
// Empty input returns a nil slice. Panics on invalid input so Upsert
// atomically rejects a bad write.
func parseImports(csv string) []string {
	if csv == "" {
		return nil
	}
	parts := strings.Split(csv, ",")
	if len(parts) > maxImports {
		panic("ariadne: too many imports")
	}
	out := make([]string, 0, len(parts))
	seen := map[string]bool{}
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p == "" {
			panic("ariadne: empty import entry")
		}
		if len(p) > maxImportPathLen {
			panic("ariadne: import path too long")
		}
		if seen[p] {
			continue // duplicate in CSV silently de-duplicated
		}
		seen[p] = true
		out = append(out, p)
	}
	return out
}

func updateFamily(base string, version int, block int64) {
	if fv := families.Get(base); fv != nil {
		f := fv.(*Family)
		f.Versions = insertSortedUnique(f.Versions, version)
		if version > f.Latest {
			f.Latest = version
			f.LatestBlock = block
		}
		families.Set(base, f)
		return
	}
	families.Set(base, &Family{
		Base:        base,
		Versions:    []int{version},
		Latest:      version,
		LatestBlock: block,
	})
}

// addEdge records that `importer` imports `imp`. importedBy[imp] is a
// nested AVL tree used as a set (value is the sentinel `true`).
func addEdge(imp, importer string) {
	var set *avl.Tree
	if v := importedBy.Get(imp); v != nil {
		set = v.(*avl.Tree)
	} else {
		set = avl.NewTree()
	}
	set.Set(importer, true)
	importedBy.Set(imp, set)
}

// removeEdge removes `importer` from importedBy[imp] if present. The
// outer entry is kept even when the set becomes empty so a later addEdge
// doesn't need to re-allocate; emptiness is cheap to filter at read time.
func removeEdge(imp, importer string) {
	v := importedBy.Get(imp)
	if v == nil {
		return
	}
	set := v.(*avl.Tree)
	set.Remove(importer)
	importedBy.Set(imp, set)
}

func getPackage(path string) (*Package, bool) {
	v := packages.Get(path)
	if v == nil {
		return nil, false
	}
	return v.(*Package), true
}

func getFamily(base string) (*Family, bool) {
	v := families.Get(base)
	if v == nil {
		return nil, false
	}
	return v.(*Family), true
}

func assertIndexer(cur realm) {
	if !cur.IsCurrent() {
		panic("ariadne: realm context mismatch")
	}
	if indexerAddr == "" || cur.Previous().Address() != indexerAddr {
		panic("ariadne: not indexer")
	}
}

// intToStr / intToStr64 are tiny helpers used only for event payloads;
// using strconv here would still be fine, but these keep the hot-path
// events allocation-free in spirit.
func intToStr(n int) string   { return itoa(int64(n)) }
func intToStr64(n int64) string { return itoa(n) }

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	neg := n < 0
	if neg {
		n = -n
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}
