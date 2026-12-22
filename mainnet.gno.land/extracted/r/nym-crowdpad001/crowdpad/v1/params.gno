package crowdpad

// Limits.
const (
	MaxMachinesPerAddress = 4  // New and Fork alike (spec A11)
	MaxUploadsPerAddress  = 10 // spec A10

	maxNameLen    = 40
	maxAuthorLen  = 40
	maxLicenceLen = 40
	maxKeyMapLen  = 96

	maxWall         = 4  // machines on the home page's positions wall (A23)
	wallCandidates  = 16 // machines the wall remembers, so a later Hide cannot empty it
	maxPreviewKeys  = 4  // keys one free preview chains (?preview=5,5,2,8)
	maxScores       = 10 // entries kept per ROM board
	defaultCooldown = 2  // blocks between one address's presses on the shared machine
	maxCooldown     = 1000

	galleryPageSize = 20 // ROMs per gallery page
	disasmPageRows  = 64 // instructions per rom/<id> page
)

// Gas bound (spec A12), from receipts, not chosen by hand: scripts/measure.py derives these figures from ONE
// scripts/measure-realm.sh run (evidence/realm/gnodev/dev18, gnodev built from the Onyx commit: same gas parameters
// as onyx-1) and fails if they disagree with this file.
//
//	maxGasPerFuel = 134,113 gas: one cycle of a ROM that does nothing but
//	                15-row wrapping DXYN draws (the costliest fuel unit)
//	intercept     = 12,087,791 gas: tx base + loading the realm and the machine + storing it
//	                (it grows with the realm's size, because every call loads the package: 9.4 M before the shared arcade, score board and wall)
//
// Every figure the pages print (deposits, -gas-wanted, -max-deposit, typical and worst press) is generated into
// gas_table.gno from the same receipts.
const (
	// defaultCycles: 300 = half a virtual second, and the floor Maze Walker needs (<= 299 cycles per step, boot 292).
	// measure.py checks that the costliest ROM at this batch stays under the 53 M design budget (measured, not assumed).
	defaultCycles = 300
	// maxCycles = (1.5B - intercept) / maxGasPerFuel, rounded down to a multiple of 10: the 3B block MaxGas
	// (which also caps one tx) with a 2x margin.
	maxCycles = 11090
)
