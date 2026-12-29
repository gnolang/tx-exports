package oracle

import "chain"

const (
	Symbol             = "GNOT/USD"
	MaxAgeBlocks int64 = 900
	MinPrice     int64 = 10000
	MaxPrice     int64 = 1000000000000
	// Two middle samples further apart than this freeze the price (5%).
	MaxPairSpreadBps int64 = 500
	MaxPosters             = 5

	BlocksPerHour        int64 = 942 // about 3.82 s a block
	ChangeDelayBlocks    int64 = 48 * BlocksPerHour
	ProposalExpiryBlocks int64 = 14 * 24 * BlocksPerHour
	CouncilThreshold           = 2
	ExecutionWindowBlocks int64 = 72 * BlocksPerHour
	RecentPosterBlocks    int64 = 14 * 24 * BlocksPerHour

	// Price speed limit (Kene, 28 Dec 2026): the published price moves toward
	// the posters' middle value by at most this much per hour.
	DefaultSpeedLimitBps int64 = 1000 // 10% an hour
	MinSpeedLimitBps     int64 = 200
	MaxSpeedLimitBps     int64 = 2500
)

// Today's three team posters; their keys stay where they are (Kene, 28 Dec).
const (
	poster1 = address("g1nvjgkpzak2kuc732zehp9zs9jczc288q9lprur")
	poster2 = address("g1wtew5qxgqzt99qspldctzlk4y8mkmzv9dla677")
	poster3 = address("g16zdeexk6qhtc5vp9vuwh5sjyx6nlw8l7ckgal5")
)

// Council signers, the same three team keys as the protocol's council. The
// placeholders map to package addresses nobody controls and must be replaced
// before any deploy.
const (
	CouncilSigner1 = "g1hept5w9kpy9ja48fen5h8q5xl7jg7k2jch9fhf"
	CouncilSigner2 = "g1uqfthka7l7as388wtnm3hmhg92d96mgecdfgzy"
	CouncilSigner3 = "g1jucmhsnchw3c33k8t53w3mdemf372nn783wfm6"
)

func signerAddress(s string) address {
	if len(s) > 6 && s[:6] == "UNSET_" {
		return chain.PackageAddress("gno.land/r/imara/unset/" + s)
	}
	return address(s)
}
