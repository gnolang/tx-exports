package parley

// Direction says which way the owner's limit points.
const (
	// Paying: the owner pays. The lowest offer is best, and an offer meets
	// the limit when it is at or below it.
	Paying = 0
	// Receiving: the owner is paid. The highest offer is best, and an offer
	// meets the limit when it is at or above it.
	Receiving = 1
)

// Status of a request.
const (
	StatusOpen      = iota // taking offers, taking locked copies, or waiting for the closing proof
	StatusMatched          // a winner is chosen; waiting for the payer to lock the payment
	StatusFunded           // the payment is locked; waiting for release
	StatusSettled          // the payee was paid
	StatusRefunded         // the payee sent the payment back
	StatusNoDeal           // the best offer did not meet the limit
	StatusNoOffers         // no offer was handed over
	StatusExpired          // the owner did not post the closing proof in time
	StatusDefaulted        // the payer did not lock the payment in time
	StatusCancelled        // the owner cancelled before any offer came in
)

var statusNames = []string{
	"open", "matched", "funded", "settled", "refunded",
	"no deal", "no offers", "expired", "defaulted", "cancelled",
}

const (
	denom = "ugnot"

	// MinOwnerDeposit and MinOfferDeposit are the smallest deposits allowed.
	MinOwnerDeposit int64 = 1000000 // 1 GNOT
	MinOfferDeposit int64 = 100000  // 0.1 GNOT
	// MaxDeposit caps a deposit so sums of deposits cannot overflow.
	MaxDeposit int64 = 1000000000000 // 1,000,000 GNOT

	// MaxOffers caps the offers on one request, which caps the work of
	// closing it. A privacy rule is always asked about exactly this many
	// offer slots.
	MaxOffers = 32
	// MaxOfferRules caps the offer rules on one request.
	MaxOfferRules = 4

	MaxTitle   = 80
	MaxDetails = 500
	// MaxSealed, MaxLocked and MaxProof cap, in hex characters, what is
	// stored or passed to a privacy rule: a sealed limit, an owner key or an
	// offer's seal; an offer's locked copy; a proof.
	MaxSealed = 128
	MaxLocked = 512
	MaxProof  = 4096
	// MaxToken caps the length of a token's name in the token registry.
	MaxToken = 200

	// Time windows, in seconds.
	MinWindow      int64 = 60
	MaxOfferWindow int64 = 30 * 24 * 60 * 60
	MaxStepWindow  int64 = 7 * 24 * 60 * 60

	// MaxAmount is the largest winning amount. It keeps amounts well inside
	// a 64-bit number, and it is the largest amount the sealed-offer proof
	// lets a filler seal.
	MaxAmount int64 = 1<<62 - 1
)

var kinds = []string{"job", "swap", "supplies", "computing", "other"}

// The query types below are what rules are asked. They are declared here,
// in this realm, so that only another realm can write a function that takes
// one. Every field is a plain value, so a rule never holds a reference into
// this realm's state.

// OfferQuery is what an offer rule is asked.
type OfferQuery struct {
	RequestID uint64
	Owner     address
	Filler    address
}

// OfferRule answers whether Filler may send an offer on the request.
type OfferRule func(q OfferQuery) bool

// PostQuery is what a privacy rule is asked when a request is posted: "are
// this sealed limit and this owner key well made?"
//
// It matters for fillers. An offer that is never handed over loses its
// deposit, so a request must not be accepted with a key that no offer could
// ever be locked to.
type PostQuery struct {
	Owner     address
	Direction int    // Paying or Receiving
	Sealed    string // the sealed limit (hex)
	OwnerKey  string // the key offers will be locked to (hex)
}

// HandOverQuery is what a privacy rule is asked when a filler hands over
// their offer: "is it proven that Locked holds what is behind Seal, and that
// the holder of OwnerKey can read it?"
type HandOverQuery struct {
	RequestID uint64
	Filler    address
	OwnerKey  string // as posted with the request (hex)
	Seal      string // the filler's sealed offer, as sent earlier (hex)
	Locked    string // the locked copy being handed over (hex)
	Context   string // ties a proof to this chain, realm, request and filler (hex, 32 bytes)
	Proof     string // the filler's proof (hex)
}

// CloseQuery is what a privacy rule is asked at closing: "is it proven that,
// among these sealed offers, the best one does (Meets = true) or does not
// (Meets = false) meet the sealed limit, and that when it does, the best
// offer is the one in slot Winner and its amount is Amount?"
//
// Seals has exactly MaxOffers entries joined by commas, one per offer slot
// in the order offers were sent. A slot with no offer, or with an offer that
// was not handed over, is an empty entry. With Meets false, Winner and
// Amount are always 0.
type CloseQuery struct {
	RequestID uint64
	Sealed    string // the sealed limit, as the owner posted it (hex)
	Direction int    // Paying or Receiving
	Seals     string // every slot's sealed offer (hex), joined by commas
	Context   string // ties a proof to this chain, realm and request (hex, 32 bytes)
	Meets     bool   // the owner's claim
	Winner    int    // the owner's claim: the slot of the best offer
	Amount    int64  // the owner's claim: that offer's amount
	Proof     string // the owner's proof (hex)
}

// A privacy rule is three checks. Each answers whether the claim in its
// query is proven.
type (
	PostCheck     func(q PostQuery) bool
	HandOverCheck func(q HandOverQuery) bool
	CloseCheck    func(q CloseQuery) bool
)

type privacyRule struct {
	post     PostCheck
	handOver HandOverCheck
	closing  CloseCheck
}

// The New...Query functions build a query. Another realm cannot write these
// structs itself, because they are declared here; a rule's own tests use
// these to make one.
func NewOfferQuery(requestID uint64, owner, filler address) OfferQuery {
	return OfferQuery{RequestID: requestID, Owner: owner, Filler: filler}
}

func NewPostQuery(owner address, direction int, sealed, ownerKey string) PostQuery {
	return PostQuery{Owner: owner, Direction: direction, Sealed: sealed, OwnerKey: ownerKey}
}

func NewHandOverQuery(requestID uint64, filler address, ownerKey, seal, locked, context, proof string) HandOverQuery {
	return HandOverQuery{
		RequestID: requestID,
		Filler:    filler,
		OwnerKey:  ownerKey,
		Seal:      seal,
		Locked:    locked,
		Context:   context,
		Proof:     proof,
	}
}

func NewCloseQuery(requestID uint64, sealed string, direction int, seals, context string, meets bool, winner int, amount int64, proof string) CloseQuery {
	return CloseQuery{
		RequestID: requestID,
		Sealed:    sealed,
		Direction: direction,
		Seals:     seals,
		Context:   context,
		Meets:     meets,
		Winner:    winner,
		Amount:    amount,
		Proof:     proof,
	}
}

type offer struct {
	filler  address
	seal    string // the sealed offer, in the form the privacy rule expects (hex)
	deposit int64  // held by this realm; 0 once returned or lost
	handed  bool   // the locked copy was handed over and its proof accepted
	locked  string // the locked copy, readable only by the owner (hex)
}

type request struct {
	id          uint64
	owner       address
	kind        string
	title       string
	details     string
	direction   int
	sealed      string
	ownerKey    string
	privacyRule string
	offerRules  []string

	ownerDeposit int64 // held by this realm; 0 once returned or lost
	offerDeposit int64 // what each offer must attach
	step         int64 // length of each later window, in seconds

	postedAt   int64
	offerEnd   int64 // offers are taken before this time
	handEnd    int64 // offers are handed over before this time
	proofEnd   int64 // the owner must close before this time
	fundEnd    int64 // set at close: the payer must fund before this time
	confirmEnd int64 // set at funding: after this time the payee may claim

	status  int
	offers  []*offer
	nHanded int
	winner  int   // index into offers, or -1
	amount  int64 // the winning amount; 0 unless there is a deal
	payment int64 // held by this realm while funded

	// A swap request can name a token, by its name in the token registry,
	// and how much of it changes hands for the ugnot. Both are public.
	token       string
	tokenAmount int64
	tokensHeld  int64 // the owner's tokens locked here; 0 once paid out or returned
}

// byDelivery reports whether the winner settles by bringing the token: a
// swap in which the owner pays ugnot and the winner delivers.
func (r *request) byDelivery() bool {
	return r.token != "" && r.direction == Paying
}

// tokensLocked reports whether the owner locked the token when posting: a
// swap in which the owner brings the token and the winner pays ugnot.
func (r *request) tokensLocked() bool {
	return r.token != "" && r.direction == Receiving
}

func (r *request) payer() address {
	if r.direction == Paying {
		return r.owner
	}
	return r.offers[r.winner].filler
}

func (r *request) payee() address {
	if r.direction == Paying {
		return r.offers[r.winner].filler
	}
	return r.owner
}

func (r *request) offerOf(filler address) (int, *offer) {
	for i, o := range r.offers {
		if o.filler == filler {
			return i, o
		}
	}
	return -1, nil
}

// seals returns the request's sealed offers in the form a privacy rule is
// asked about them: MaxOffers entries joined by commas, empty for a slot
// with no handed-over offer.
func (r *request) seals() string {
	parts := make([]string, MaxOffers)
	for i, o := range r.offers {
		if o.handed {
			parts[i] = o.seal
		}
	}
	out := ""
	for i, p := range parts {
		if i > 0 {
			out += ","
		}
		out += p
	}
	return out
}
