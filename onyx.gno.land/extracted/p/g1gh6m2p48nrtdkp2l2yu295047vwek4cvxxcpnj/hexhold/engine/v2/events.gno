package engine

// Event kinds, in the order a turn produces them.
const (
	EvForfeit     = iota // Player lost Gold for not revealing
	EvShieldEnded        // Player attacked and gave up the newcomer shield
	EvRejected           // Player's order number Order was skipped; Reason says why
	EvRecruited          // Units joined Tile
	EvBuilt              // Building went up on Tile
	EvDeparted           // Units left From for Tile
	EvClash              // two armies met between From and Tile; see Sides
	EvReinforced         // Units of Player arrived at their own Tile
	EvBattle             // a fight for Tile; see Sides
	EvCaptured           // Tile went from Prev to Player
)

// Side is one participant of a fight.
type Side struct {
	Player    int // 0 for neutral guards
	Defending bool
	Before    Units
	After     Units
	Power     int // strength after every bonus, in hundredths of a stat point
	Luck      int // percent
}

// Event is one step of a turn. Replaying the events of a turn in order shows
// every change to the hexes; the fields in use depend on Kind.
type Event struct {
	Kind     int
	Player   int
	Prev     int
	Tile     int
	From     int
	Units    Units
	Building int
	Gold     int // spent or lost
	Order    int // index in the player's orders
	Reason   string
	Sides    []Side
}
