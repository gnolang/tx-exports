package ariadne

// Package is the record Ariadne keeps for each deployed gno package or realm.
// Imports is the full list of import paths exactly as they appear in the
// package's .gno files (excluding _test.gno and _filetest.gno files); the
// crawler parses them off-chain and pushes the list through Upsert.
type Package struct {
	Path     string   // full path, e.g. "gno.land/p/nt/avl/v1"
	Kind     string   // "package" | "realm"
	Family   string   // Path without the trailing /vN, e.g. "gno.land/p/nt/avl"
	Version  int      // N from /vN; -1 if unversioned
	Imports  []string // full import paths, stdlib kept
	Deployer address  // package deployer
	Block    int64    // deploy height
}

// Family groups together every published version of the same base path.
// Versions is kept sorted ascending; Latest is the greatest value in
// Versions, and LatestBlock the block at which that version was first seen.
type Family struct {
	Base        string // family base, e.g. "gno.land/p/nt/avl"
	Versions    []int  // sorted ascending
	Latest      int    // Versions[len-1], or -1 if unversioned-only
	LatestBlock int64  // block at which Latest was first seen
}
