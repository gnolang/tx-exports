package speakeasy

import (
	"strings"

	"gno.land/p/nt/avl/v0"
)

// Deposit limits, in base units; 0 means no limit. MaxPerWallet caps what
// one address may ever deposit, in total; MaxTotal caps what the vault holds
// for notes at any time. `speakeasy deploy -max-per-wallet 10 -max-total
// 1000` rewrites the two lines below; the default deploys with no limits.
// They are fixed for the life of the deployment and never block a
// withdrawal, a private send or a ragequit.

// MaxPerWallet is the most one address may deposit, in total.
const MaxPerWallet int64 = 10000000

// MaxTotal is the most the vault may hold for notes at once.
const MaxTotal int64 = 1000000000

// Warning, when set, is shown first on the realm page.
// `speakeasy deploy -warning` sets it.
const Warning = "Unaudited hackathon deployment for Gnome Tavern. It uses testnet proving keys and the BN254 curve, which the Ethereum Foundation now advises treating as insecure. Deposits are capped at 10 GNOT per address and 1,000 GNOT in total. Use it at your own risk."

// StatusPage, when set, is the realm path of this vault's status page,
// linked from the realm page. `speakeasy deploy -status-page` sets it.
const StatusPage = "gno.land/r/g19m3rt0ahcfe9j75jnjyyk5p2uqfkd55n8vqsml/speakeasy/status"

// depositedBy is each address's running deposit total, kept only when
// MaxPerWallet is set. Deposits and their senders are public already.
var depositedBy = avl.NewTree()

func init() {
	if MaxPerWallet < 0 || MaxTotal < 0 {
		panic("deposit limits cannot be negative")
	}
}

// checkLimits refuses a deposit of amount from an address that has already
// deposited prior, into a vault holding held.
func checkLimits(prior, held, amount int64) {
	if msg := limitError(MaxPerWallet, MaxTotal, prior, held, amount); msg != "" {
		panic(msg)
	}
}

// limitError is checkLimits with the limits as arguments, for tests.
func limitError(perWallet, total, prior, held, amount int64) string {
	if perWallet > 0 && amount > perWallet-prior {
		return "deposit over this vault's limit of " + fmtAmount(perWallet) + " per address (already deposited: " + fmtAmount(prior) + ")"
	}
	if total > 0 && amount > total-held {
		return "deposit over this vault's total limit of " + fmtAmount(total) + " (held now: " + fmtAmount(held) + ")"
	}
	return ""
}

func depositedFrom(a address) int64 {
	if v := depositedBy.Get(string(a)); v != nil {
		return v.(int64)
	}
	return 0
}

// noteDeposit adds amount to a's running total (only when it is limited).
func noteDeposit(a address, amount int64) {
	if MaxPerWallet > 0 {
		depositedBy.Set(string(a), depositedFrom(a)+amount)
	}
}

// DepositLimits returns the per-address and total limits in base units
// (0: none), for clients.
func DepositLimits() (perWallet, total int64) { return MaxPerWallet, MaxTotal }

// DepositedBy returns what addr has deposited so far, in base units (0 when
// the vault has no per-address limit).
func DepositedBy(addr string) int64 { return depositedFrom(address(addr)) }

// limitsLine describes the limits for the realm page.
func limitsLine() string {
	if MaxPerWallet == 0 && MaxTotal == 0 {
		return "none."
	}
	s := ""
	if MaxPerWallet > 0 {
		s = limitAmount(MaxPerWallet) + " per address, in total"
	}
	if MaxTotal > 0 {
		if s != "" {
			s += "; "
		}
		s += limitAmount(MaxTotal) + " held by the vault at once"
	}
	never := "Withdrawals and private sends"
	if ASP != "" {
		never = "Withdrawals, private sends and ragequit"
	}
	return s + ". " + never + " are never limited. Fixed at deploy."
}

// groupThousands writes the whole part of a decimal amount with commas
// ("1000.5" becomes "1,000.5"), for the limits line.
func groupThousands(s string) string {
	whole, frac := s, ""
	if i := strings.IndexByte(s, '.'); i >= 0 {
		whole, frac = s[:i], s[i:]
	}
	for i := len(whole) - 3; i > 0; i -= 3 {
		whole = whole[:i] + "," + whole[i:]
	}
	return whole + frac
}

// limitAmount is fmtAmount with thousands grouped.
func limitAmount(u int64) string {
	return groupThousands(fmtUnits(u, AssetDecimals())) + " " + AssetSymbol()
}

// warningBlock is Warning as a gnoweb alert, or "" when there is none.
func warningBlock() string {
	if Warning == "" {
		return ""
	}
	return "> [!WARNING]\n> " + Warning + "\n\n"
}

// statusLink links the status page, or "" when there is none.
func statusLink() string {
	if StatusPage == "" {
		return ""
	}
	return "Live activity and charts: [the status page](" + strings.TrimPrefix(StatusPage, "gno.land") + ").\n\n"
}
