package tavernbrawl

// Stats are a hero's combat attributes. They are rolled once at mint time
// and never change, so every battle can be replayed from the stored data.
type Stats struct {
	HP      int // starting hit points for every battle
	Attack  int // base damage per hit
	Defense int // reduces incoming damage
	Speed   int // decides who strikes first and the dodge chance
}

// Hero is the game-side record of a minted Tavern Brawl NFT.
// The NFT ownership itself lives in the GRC721 ledger (see tavernbrawl.gno);
// the hero ID is the GRC721 token ID.
type Hero struct {
	ID        int
	Name      string
	Class     string // cosmetic archetype, drives the card artwork
	Owner     address
	Stats     Stats
	Wins      int
	Losses    int
	Rating    int   // Elo-like score, starts at StartRating
	MintedAt  int64 // block height at mint
	LastFight int64 // block height of this hero's last challenge (cooldown)
}

// Round is one swing in a battle. Attacker is 0 for the challenger, 1 for the defender.
type Round struct {
	Attacker int
	Damage   int
	Crit     bool
	Dodged   bool
	HPLeft   [2]int // HP of [challenger, defender] after this swing
}

// Battle is an immutable record of a resolved fight.
// Seed + the two stat snapshots are enough to re-run Simulate and get
// exactly the same Rounds: that is what makes results verifiable.
type Battle struct {
	ID           int
	Height       int64
	Seed         uint64
	ChallengerID int
	DefenderID   int
	Snapshot     [2]Stats // stats of [challenger, defender] at fight time
	Rounds       []Round
	WinnerID     int
	RatingDelta  int // points moved from loser to winner
}
