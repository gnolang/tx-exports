package core

// Deploy-time configuration (mainnet plan §2.4 M-27, §5.4). Everything that
// differs per chain lives in this file, so staging (WP-H,
// deploy/realms/<chain>.json) rewrites one file and its gate can refuse an
// Onyx address in a mainnet stage. The source carries the Onyx values.

// Roles are separate on purpose (S-8): the admin can only propose
// timelocked parameter changes and never holds funds (I-1); the treasury
// only receives fees; the platform engine author only claims and
// deprecates the platform engines and registers their reserved
// fingerprints. The admin here is the bootstrap admin (= the deployer):
// admin.transfer hands it to the 2/3 multisig before minter.add (§5.7).
var (
	initialAdmin    = address("g1zufsttlwh5gczs7kl9v25q7p7ez79apxl2a8vq")
	initialTreasury = address("g1a3mu3vapl9wr6p9qe2mfgshm0htyrc3wmwuqet")
	platformAuthor  = address("g1lstcgfqlgnsfd50fcvx03kgcjm2mv50pdwlgcq")
)

// reservedFP is a platform engine whose art is public before its adapter
// registers (Onyx p/ packages, the TS twins in the site bundle). Its sample
// fingerprint exists in core from the enable tx, so nobody but its author
// can ever register it (ENG-M1, I-14).
type reservedFP struct {
	name, fingerprint string
	author            address
}

// reservedFingerprints: sha256(Render(engine.SampleInput())) of each
// platform engine, from docs/engines/README.md (2026-11-04; the v2 and new
// engines 2026-11-11, each checked against its art package in
// z_reserved_fp_filetest.gno); the upload
// card's is sha256 of the v2 card (engines/upload render.gno cardSVG =
// upload.CardFingerprint, WP-F 2026-11-10; it holds no path text, so it is
// the same on every chain).
var reservedFingerprints = []reservedFP{
	{"genesis", "a9eb40c4aef4fa3d80adcccc28db007ce93f0728a5b07c3805a42777fef4e8c9", platformAuthor},
	{"kilim", "7c8eef053f2934fd380052afb732757b93a262aaf91012ad3ead8c94735deee0", platformAuthor},
	{"strata", "678329dca3b1779f419303b987599f8ba08081c52027819548d72c54a42d1395", platformAuthor},
	{"rubrica", "94976a6b2ff033d26c685fca5ad8a0feb1023b795a7af7cf84fd6c2d7733959f", platformAuthor},
	{"cantiere", "da3f50c09c0528943b9ba1341aebd3825bafdfca91e400c1d3185c8ce57a4720", platformAuthor},
	{"giornate", "d4e4e9e530cc25a7ecaba21bc44444cd7958b112d6981a7b094883257321f3b1", platformAuthor},
	{"upload", "0e414b46db68c64891aadfb4e1fc18ef63d9711907538b659b61b41c7d34efd1", platformAuthor},
	{"sima", "bbc39e8daf3e8c4501ebb1130b7990d7151b52d4623e2ca3de9eaf2f6633f7cc", platformAuthor},
	{"ebru", "bb69fb3b0400d4e15156f9feeb400ffa882c1143872e4278c7f4fc254699c6d8", platformAuthor},
	{"cinar", "95d4922c9f9cdb02ab96e88c1628deb179ebb8d327054ab64d12040b38c00e83", platformAuthor},
	{"pafta", "ecba9be924f2f04fa5d4e05f9b87d32fb5547208b05d8ca36c0fa2ece9a0c4d7", platformAuthor},
	{"katman", "f8418846a3c0632a7e89b9728127effb4567ee3523067f265ee50d7c191345ef", platformAuthor},
}

// staticDeniedRealms are the platform realms next to core (paths relative
// to core's parent, README package map) that can never spend an incoming
// payment. They are refused as payees and treasury from deploy on (SA-L5,
// M-17); the admin adds others with payee.deny (I-18: additions only).
var staticDeniedRealms = []string{
	"mint/v1", "market/v1", "reader", "gallery",
	"engines/genesis", "engines/kilim", "engines/strata", "engines/rubrica", "engines/cantiere",
	"engines/giornate", "engines/upload", "engines/sima", "engines/ebru", "engines/cinar", "engines/pafta",
	"engines/katman",
	"assets/v1", "randomness/drand", "offers/v1", "mint/v2", "market/v2",
}
