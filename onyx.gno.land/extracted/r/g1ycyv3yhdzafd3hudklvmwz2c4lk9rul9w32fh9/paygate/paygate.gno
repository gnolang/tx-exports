// Package paygate is a pay-per-call gate for APIs and agents, as a single
// Gno realm.
//
// A provider registers a service with a price in ugnot per call. A buyer
// (a person, or an agent acting for one) buys call credits up front by
// sending ugnot to this realm; the coins sit in escrow here. Every call
// spends one credit, moves its price from the buyer's escrow to the
// provider's withdrawable balance, and leaves an on-chain receipt.
// Unused credits are refundable at any time, and providers withdraw
// their earnings whenever they like.
//
// Money invariant: at all times,
//
//	escrowHeld == sum(unused credits * price paid) + sum(provider balances)
//
// and the realm's ugnot balance backs escrowHeld (plus any stray coins
// sent to the realm address outside BuyCredits, which are never counted).
package paygate

import (
	"chain"
	"chain/banker"
	"chain/runtime"
	"chain/runtime/unsafe"
	"strconv"
	"strings"
)

const (
	denom        = "ugnot"
	maxNameLen   = 64
	maxDescLen   = 280
	maxNoteLen   = 140
	maxPrice     = 1_000_000_000_000 // ugnot per call
	maxCalls     = 100_000           // credits per purchase / refund
	maxRenderSvc = 50                // catalog rows shown by Render
	maxRenderRc  = 20                // receipts shown by Render
)

// Service is one provider offering. Price is ugnot per call.
type Service struct {
	ID       int64
	Provider address
	Name     string
	Desc     string
	Price    int64
	Calls    int64 // lifetime paid calls
	Earned   int64 // lifetime ugnot earned (before withdrawals)
	Active   bool
}

// Receipt is the on-chain record of one paid call.
type Receipt struct {
	ID        int64
	ServiceID int64
	Buyer     address
	Price     int64 // ugnot charged for this call
	Height    int64 // chain height of the call
	Note      string
}

var (
	services []*Service
	receipts []*Receipt

	// credits[key(buyer, serviceID)] = unused call credits.
	credits = make(map[string]int64)
	// balances[provider] = ugnot earned and not yet withdrawn.
	balances = make(map[string]int64)

	escrowHeld  int64 // ugnot this realm owes to buyers + providers
	totalCalls  int64
	totalVolume int64 // lifetime ugnot moved buyer -> provider
)

// --- provider side -------------------------------------------------------

// RegisterService lists a new service for the caller and returns its ID
// (IDs start at 1). The caller becomes the provider: only it can pause
// the service or withdraw its earnings.
func RegisterService(cur realm, name, desc string, price int64) int64 {
	provider := cur.Previous().Address()
	if len(name) == 0 || len(name) > maxNameLen {
		panic("paygate: name must be 1-64 characters")
	}
	if len(desc) > maxDescLen {
		panic("paygate: description too long (max 280 characters)")
	}
	if price <= 0 || price > maxPrice {
		panic("paygate: price must be between 1 and 1000000000000 ugnot")
	}
	id := int64(len(services)) + 1
	services = append(services, &Service{
		ID:       id,
		Provider: provider,
		Name:     name,
		Desc:     desc,
		Price:    price,
		Active:   true,
	})
	return id
}

// Note: a service's price is immutable. Credits are bought and refunded
// at the listed price, so repricing a live service would break the
// escrow invariant. To change price, pause this service and register a
// new one; existing credits stay refundable at the price paid.

// SetActive pauses or resumes a service. A paused service sells no new
// credits and accepts no calls; refunds and withdrawals still work.
func SetActive(cur realm, serviceID int64, active bool) {
	svc := mustService(serviceID)
	mustProvider(cur, svc)
	svc.Active = active
}

// Withdraw sends amount ugnot of the caller's earned balance back to the
// caller. Only the provider that earned it can withdraw it, because the
// balance is keyed by the caller's own address.
func Withdraw(cur realm, amount int64) {
	provider := cur.Previous().Address()
	if amount <= 0 {
		panic("paygate: withdraw amount must be positive")
	}
	bal := balances[string(provider)]
	if amount > bal {
		panic("paygate: withdraw exceeds earned balance")
	}
	// Effects before interaction: debit first, then send.
	balances[string(provider)] = bal - amount
	escrowHeld -= amount
	sendUgnot(cur, provider, amount)
}

// --- buyer side ----------------------------------------------------------

// BuyCredits buys `calls` call credits for a service. The caller must
// attach exactly price*calls ugnot as the transaction send envelope
// (gnokey -send "<amount>ugnot").
//
// Only a direct user call (maketx call) is accepted. unsafe.OriginSend()
// describes the envelope of the originating message; if an intermediary
// realm or a maketx run script could call this, it could present an
// envelope that never landed at this realm and mint itself credits
// backed by other people's escrow. The IsUserCall guard closes that.
func BuyCredits(cur realm, serviceID, calls int64) int64 {
	if !cur.Previous().IsUserCall() {
		panic("paygate: BuyCredits only accepts a direct user call (maketx call)")
	}
	svc := mustService(serviceID)
	if !svc.Active {
		panic("paygate: service is paused")
	}
	if calls <= 0 || calls > maxCalls {
		panic("paygate: calls must be between 1 and 100000")
	}
	total := svc.Price * calls // price <= 1e12, calls <= 1e5: no int64 overflow
	sent := unsafe.OriginSend()
	if len(sent) != 1 || sent[0].Denom != denom || sent[0].Amount != total {
		panic("paygate: send exactly " + strconv.FormatInt(total, 10) +
			"ugnot with this call")
	}
	buyer := cur.Previous().Address()
	credits[creditKey(buyer, serviceID)] += calls
	escrowHeld += total
	return credits[creditKey(buyer, serviceID)]
}

// CallService spends one of the caller's credits on a service, credits
// the provider, and records a receipt. It returns the receipt ID. The
// optional note (max 140 chars) is stored on the receipt, e.g. a request
// hash or job ID the provider can match off-chain.
//
// Unlike BuyCredits this needs no user-call guard: the credit debited
// belongs to cur.Previous(), so an intermediary realm can only ever
// spend its own credits. That is what lets an agent realm pay for calls.
func CallService(cur realm, serviceID int64, note string) int64 {
	svc := mustService(serviceID)
	if !svc.Active {
		panic("paygate: service is paused")
	}
	if len(note) > maxNoteLen {
		panic("paygate: note too long (max 140 characters)")
	}
	buyer := cur.Previous().Address()
	key := creditKey(buyer, serviceID)
	if credits[key] <= 0 {
		panic("paygate: no credits for this service; BuyCredits first")
	}
	credits[key]--
	balances[string(svc.Provider)] += svc.Price
	svc.Calls++
	svc.Earned += svc.Price
	totalCalls++
	totalVolume += svc.Price
	id := int64(len(receipts)) + 1
	receipts = append(receipts, &Receipt{
		ID:        id,
		ServiceID: serviceID,
		Buyer:     buyer,
		Price:     svc.Price,
		Height:    runtime.ChainHeight(),
		Note:      note,
	})
	return id
}

// RefundCredits returns `calls` unused credits to the caller as ugnot at
// the price they were bought at (prices are immutable). Works even while
// the service is paused.
func RefundCredits(cur realm, serviceID, calls int64) {
	svc := mustService(serviceID)
	if calls <= 0 || calls > maxCalls {
		panic("paygate: calls must be between 1 and 100000")
	}
	buyer := cur.Previous().Address()
	key := creditKey(buyer, serviceID)
	if credits[key] < calls {
		panic("paygate: refund exceeds unused credits")
	}
	amount := svc.Price * calls
	// Effects before interaction: debit first, then send.
	credits[key] -= calls
	escrowHeld -= amount
	sendUgnot(cur, buyer, amount)
}

// --- views ---------------------------------------------------------------

// CreditOf returns buyer's unused credits for a service.
func CreditOf(buyer address, serviceID int64) int64 {
	return credits[creditKey(buyer, serviceID)]
}

// ProviderBalanceOf returns provider's earned, not-yet-withdrawn ugnot.
func ProviderBalanceOf(provider address) int64 {
	return balances[string(provider)]
}

// ServiceCount returns how many services are registered.
func ServiceCount() int64 {
	return int64(len(services))
}

// ReceiptCount returns how many paid calls have been recorded.
func ReceiptCount() int64 {
	return int64(len(receipts))
}

// EscrowHeld returns the ugnot this realm currently owes to buyers
// (unused credits) plus providers (unwithdrawn earnings).
func EscrowHeld() int64 {
	return escrowHeld
}

// Render is the public catalog page: stats, services, latest receipts.
// Paths: "" (catalog), "service/<id>", "receipts".
func Render(path string) string {
	switch {
	case path == "":
		return renderHome()
	case path == "receipts":
		return renderReceipts()
	case strings.HasPrefix(path, "service/"):
		id, err := strconv.ParseInt(strings.TrimPrefix(path, "service/"), 10, 64)
		if err != nil || id < 1 || id > int64(len(services)) {
			return "# Paygate\n\nService not found.\n"
		}
		return renderService(services[id-1])
	default:
		return "# Paygate\n\nNot found. Try the catalog at the realm root, or `receipts`.\n"
	}
}

func renderHome() string {
	var b strings.Builder
	b.WriteString("# Paygate — pay-per-call for APIs & agents\n\n")
	b.WriteString("Providers list a service with a price per call. Buyers prepay " +
		"call credits in ugnot (escrowed here), each call spends one credit " +
		"and leaves an on-chain receipt, unused credits are refundable, and " +
		"providers withdraw their earnings.\n\n")
	b.WriteString("## Stats\n\n")
	b.WriteString("- Services: " + itoa(int64(len(services))) + "\n")
	b.WriteString("- Paid calls: " + itoa(totalCalls) + "\n")
	b.WriteString("- Volume: " + itoa(totalVolume) + " ugnot\n")
	b.WriteString("- Escrow held: " + itoa(escrowHeld) + " ugnot\n\n")
	b.WriteString("## Services\n\n")
	if len(services) == 0 {
		b.WriteString("_No services yet. Be the first: call `RegisterService`._\n")
		return b.String()
	}
	b.WriteString("| ID | Service | Price / call | Calls | Provider |\n")
	b.WriteString("|---|---|---|---|---|\n")
	shown := len(services)
	if shown > maxRenderSvc {
		shown = maxRenderSvc
	}
	for _, svc := range services[:shown] {
		status := ""
		if !svc.Active {
			status = " (paused)"
		}
		b.WriteString("| " + itoa(svc.ID) + " | " + md(svc.Name) + status +
			" | " + itoa(svc.Price) + " ugnot | " + itoa(svc.Calls) +
			" | `" + string(svc.Provider) + "` |\n")
	}
	if len(services) > shown {
		b.WriteString("\n_Showing first " + itoa(int64(shown)) + " of " +
			itoa(int64(len(services))) + " services._\n")
	}
	b.WriteString("\nOpen `service/<id>` for details, `receipts` for the latest paid calls.\n")
	return b.String()
}

func renderService(svc *Service) string {
	var b strings.Builder
	b.WriteString("# " + md(svc.Name) + "\n\n")
	if svc.Desc != "" {
		b.WriteString(md(svc.Desc) + "\n\n")
	}
	status := "active"
	if !svc.Active {
		status = "paused"
	}
	b.WriteString("- Service ID: " + itoa(svc.ID) + "\n")
	b.WriteString("- Provider: `" + string(svc.Provider) + "`\n")
	b.WriteString("- Price: " + itoa(svc.Price) + " ugnot / call\n")
	b.WriteString("- Status: " + status + "\n")
	b.WriteString("- Paid calls: " + itoa(svc.Calls) + "\n")
	b.WriteString("- Earned: " + itoa(svc.Earned) + " ugnot\n\n")
	b.WriteString("Buy credits with `BuyCredits(serviceID, calls)` attaching " +
		"exactly `price * calls` ugnot, then spend them with " +
		"`CallService(serviceID, note)`.\n")
	return b.String()
}

func renderReceipts() string {
	var b strings.Builder
	b.WriteString("# Paygate — latest receipts\n\n")
	if len(receipts) == 0 {
		b.WriteString("_No paid calls yet._\n")
		return b.String()
	}
	b.WriteString("| Receipt | Service | Buyer | Price | Height | Note |\n")
	b.WriteString("|---|---|---|---|---|---|\n")
	start := len(receipts) - maxRenderRc
	if start < 0 {
		start = 0
	}
	for i := len(receipts) - 1; i >= start; i-- {
		r := receipts[i]
		b.WriteString("| " + itoa(r.ID) + " | " + itoa(r.ServiceID) +
			" | `" + string(r.Buyer) + "` | " + itoa(r.Price) +
			" ugnot | " + itoa(r.Height) + " | " + md(r.Note) + " |\n")
	}
	return b.String()
}

// --- internals -----------------------------------------------------------

func mustService(serviceID int64) *Service {
	if serviceID < 1 || serviceID > int64(len(services)) {
		panic("paygate: unknown service ID")
	}
	return services[serviceID-1]
}

func mustProvider(cur realm, svc *Service) {
	if cur.Previous().Address() != svc.Provider {
		panic("paygate: only the provider can do that")
	}
}

func creditKey(buyer address, serviceID int64) string {
	return string(buyer) + "/" + itoa(serviceID)
}

func sendUgnot(cur realm, to address, amount int64) {
	b := banker.NewBanker(banker.BankerTypeRealmSend, cur)
	b.SendCoins(cur.Address(), to, chain.Coins{{Denom: denom, Amount: amount}})
}

func itoa(v int64) string {
	return strconv.FormatInt(v, 10)
}

// md strips characters that would break the Render markdown tables or
// inject links/headings from user-supplied names, descriptions, notes.
func md(s string) string {
	r := strings.NewReplacer(
		"\n", " ", "\r", " ", "|", "/", "`", "'",
		"[", "(", "]", ")", "<", "(", ">", ")",
	)
	return r.Replace(s)
}
