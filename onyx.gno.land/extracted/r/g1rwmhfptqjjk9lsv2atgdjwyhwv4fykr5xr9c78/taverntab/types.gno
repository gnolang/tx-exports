package taverntab

// Member is one person sharing a tab. The address is the identity;
// the name is only a display label chosen when joining.
type Member struct {
	addr address
	name string
}

// Share is one member's portion of one expense, frozen at the moment
// the expense is added. Freezing shares means members who join later
// never owe for expenses that happened before they arrived.
type Share struct {
	addr   address
	amount int64
}

// Expense is a single payment one member made for the group.
// Amounts are integer minor units (think ugnot, or cents): no floats,
// so every split is exact and auditable.
type Expense struct {
	id     int
	payer  address
	amount int64
	note   string
	shares []Share
}

// Tab is one shared bill: a trip, a dinner, a tavern night.
type Tab struct {
	id       int
	title    string
	owner    address
	members  []Member
	expenses []Expense
	closed   bool
}
