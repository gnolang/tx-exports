package launcher

import (
	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc20/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
	"gno.land/r/gnoland/wugnot"
	"gno.land/r/nt/grc20reg/v0"
)

// Fees are taken off the top of each buy, before the curve sees the money,
// so the curve invariant always holds on the net amount.
const (
	creatorFeePct  = 1
	protocolFeePct = 1
)

var (
	tokens      avl.Tree // token id maps to its token state
	symbols     avl.Tree // symbol maps to its token id
	nextTokenID seqid.ID
)

type tokenState struct {
	token        *grc20.Token
	ledger       *grc20.PrivateLedger
	creator      address
	description  string
	image        string
	sold         int64
	reserve      int64
	protocolFees int64
	graduated    bool
	escrowTokens int64
	escrowWugnot int64
}

// TokenInfo is the read view of one token. Nothing in here lets the
// caller touch the ledger.
type TokenInfo struct {
	ID           string
	Name         string
	Symbol       string
	Description  string
	Image        string
	Creator      address
	Sold         int64
	Reserve      int64
	ProtocolFees int64
	Graduated    bool
	EscrowTokens int64
	EscrowWugnot int64
	TotalSupply  int64
}

func Create(cur realm, name, symbol, description, image string) string {
	if symbols.Has(symbol) {
		panic("token already exists")
	}
	creator := cur.Previous().Address()
	token, ledger := grc20.NewToken(name, symbol, tokenDecimals, nextTokenID.Next(), cur)
	st := &tokenState{
		token:       token,
		ledger:      ledger,
		creator:     creator,
		description: description,
		image:       image,
	}
	tokens.Set(token.ID(), st)
	symbols.Set(symbol, token.ID())
	grc20reg.Register(cross(cur), token, symbol)
	return token.ID()
}

// Buy spends maxPay WUGNOT on the curve and returns the tokens bought.
// The buyer must have approved this realm to spend their WUGNOT first.
func Buy(cur realm, tokenID string, maxPay int64) int64 {
	st := mustGet(tokenID)
	if st.graduated {
		panic("token graduated")
	}
	if maxPay <= 0 {
		panic("pay must be positive")
	}
	buyer := cur.Previous().Address()
	factory := cur.Address()
	wugnot.TransferFrom(cross(cur), buyer, factory, maxPay)
	creatorFee, _, _ := splitFees(maxPay)
	if creatorFee > 0 {
		wugnot.Transfer(cross(cur), st.creator, creatorFee)
	}
	out := applyBuy(st, buyer, maxPay)
	return out
}

// Sell burns amount tokens and returns the WUGNOT paid out.
func Sell(cur realm, tokenID string, amount int64) int64 {
	st := mustGet(tokenID)
	if st.graduated {
		panic("token graduated")
	}
	seller := cur.Previous().Address()
	payout := applySell(st, seller, amount)
	wugnot.Transfer(cross(cur), seller, payout)
	return payout
}

// Graduate locks the token once the curve is full. The pool reserve is
// minted to the factory and held, with the collected WUGNOT, as escrow
// for the GnoSwap pool. Pool creation itself is wired in separately,
// the CreatePool call is still unverified, see design.md.
func Graduate(cur realm, tokenID string) {
	st := mustGet(tokenID)
	if st.graduated {
		panic("token already graduated")
	}
	if st.reserve < graduationAt {
		panic("curve not full yet")
	}
	factory := cur.Address()
	checkErr(st.ledger.Mint(factory, poolReserve))
	st.escrowTokens = poolReserve
	st.escrowWugnot = st.reserve
	st.graduated = true
}

func GetToken(tokenID string) TokenInfo {
	st := mustGet(tokenID)
	return TokenInfo{
		ID:           st.token.ID(),
		Name:         st.token.GetName(),
		Symbol:       st.token.GetSymbol(),
		Description:  st.description,
		Image:        st.image,
		Creator:      st.creator,
		Sold:         st.sold,
		Reserve:      st.reserve,
		ProtocolFees: st.protocolFees,
		Graduated:    st.graduated,
		EscrowTokens: st.escrowTokens,
		EscrowWugnot: st.escrowWugnot,
		TotalSupply:  st.token.TotalSupply(),
	}
}

func ListTokens() []string {
	ids := make([]string, 0, tokens.Size())
	tokens.Iterate("", "", func(key string, value any) bool {
		ids = append(ids, key)
		return false
	})
	return ids
}

// Price returns the current price in WUGNOT per token, scaled by 1e9.
func Price(tokenID string) int64 {
	st := mustGet(tokenID)
	return curvePrice(st.reserve, st.sold)
}

// CurveState returns tokens sold, WUGNOT collected, and graduated flag.
func CurveState(tokenID string) (int64, int64, bool) {
	st := mustGet(tokenID)
	return st.sold, st.reserve, st.graduated
}

// GraduationEscrow returns the tokens and WUGNOT held for the pool.
// Both are zero until the token graduates.
func GraduationEscrow(tokenID string) (int64, int64) {
	st := mustGet(tokenID)
	return st.escrowTokens, st.escrowWugnot
}

func Render(path string) string {
	out := "# Moonshine\n\n"
	out += "Home brewed tokens on a bonding curve. Buy early, graduate to GnoSwap.\n\n"
	if tokens.Size() == 0 {
		out += "No tokens yet.\n"
		return out
	}
	tokens.Iterate("", "", func(key string, value any) bool {
		st := value.(*tokenState)
		status := "live"
		if st.graduated {
			status = "graduated"
		}
		out += ufmt.Sprintf("* %s (%s) price %d reserve %d %s\n",
			st.token.GetSymbol(), key, curvePrice(st.reserve, st.sold), st.reserve, status)
		return false
	})
	return out
}

// splitFees carves the creator and protocol cut out of a buy. The rest
// is what actually goes into the curve.
func splitFees(pay int64) (creator, protocol, curveIn int64) {
	creator = pay * creatorFeePct / 100
	protocol = pay * protocolFeePct / 100
	curveIn = pay - creator - protocol
	return creator, protocol, curveIn
}

// applyBuy runs the curve side of a buy: price the net payment, mint the
// tokens, update the reserves. It moves no WUGNOT, the caller does that.
func applyBuy(st *tokenState, buyer address, pay int64) int64 {
	_, protocolFee, curveIn := splitFees(pay)
	out := buyOut(st.reserve, st.sold, curveIn)
	if out <= 0 {
		panic("buy too small")
	}
	if st.sold+out > curveSupply {
		panic("curve sold out")
	}
	checkErr(st.ledger.Mint(buyer, out))
	st.sold += out
	st.reserve += curveIn
	st.protocolFees += protocolFee
	return out
}

// applySell runs the curve side of a sell: price the tokens, burn them,
// update the reserves. It moves no WUGNOT, the caller does that.
func applySell(st *tokenState, seller address, amount int64) int64 {
	if amount <= 0 {
		panic("amount must be positive")
	}
	if st.token.BalanceOf(seller) < amount {
		panic("insufficient balance")
	}
	payout := sellOut(st.reserve, st.sold, amount)
	if payout <= 0 {
		panic("sell too small")
	}
	if payout > st.reserve {
		panic("curve cannot cover payout")
	}
	checkErr(st.ledger.Burn(seller, amount))
	st.sold -= amount
	st.reserve -= payout
	return payout
}

func mustGet(tokenID string) *tokenState {
	v := tokens.Get(tokenID)
	if v == nil {
		panic("unknown token")
	}
	return v.(*tokenState)
}

func checkErr(err error) {
	if err != nil {
		panic(err)
	}
}
