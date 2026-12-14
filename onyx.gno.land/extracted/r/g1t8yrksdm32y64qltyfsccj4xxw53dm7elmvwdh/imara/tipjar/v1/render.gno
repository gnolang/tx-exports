package tipjar

import (
	"chain"
	"strconv"
	"strings"

	"gno.land/p/moul/md/v0"
	"gno.land/p/moul/txlink/v0"
	"gno.land/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/payments/v1"
)

const RealmPath = "gno.land/r/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/tipjar/v1"

func amountText(amount uint64) string {
	fraction := strconv.FormatUint(amount%1000000, 10)
	fraction = strings.Repeat("0", 6-len(fraction)) + fraction
	return key(amount/1000000) + "." + fraction + " IMD"
}

func requestText(id uint64) string {
	request, found := GetRequest(id)
	if !found { return "Request not found.\n" }
	out := "## Request " + key(id) + "\n\nStatus: **" + Status(id) + "**\n\n"
	out += "Amount: " + amountText(request.Amount()) + " (" + key(request.Amount()) + " micro-IMD)\n\n"
	out += "Memo: " + md.EscapeText(request.Memo()) + "\n\nPayee: `" + string(request.Payee()) + "`\n\n"
	out += "Expires at block " + strconv.FormatInt(request.ExpiresAt(), 10) + " (exclusive).\n\n"
	if Status(id) == "open" {
		approve := txlink.Realm(payments.IMDRealm).Call("Approve", "spender", string(chain.PackageAddress(RealmPath)), "amount", key(request.Amount()))
		out += "1. [Approve exactly " + amountText(request.Amount()) + "](" + approve + ") to this example realm.\n"
		out += "2. [Checkout request " + key(id) + "](" + txlink.Realm(RealmPath).Call("Checkout", "id", key(id)) + ").\n\n"
		out += "Review both transactions in your wallet. No native GNOT send is required; leave GNOT for gas/storage.\n\n"
	}
	if receipt, paid := GetReceipt(id); paid {
		out += "Paid by: `" + string(receipt.Payer()) + "` at block " + strconv.FormatInt(receipt.Height(), 10) + ".\n\n"
	}
	return out
}

func Render(path string) string {
	out := "# IMD payments example\n\nOnyx testnet only. Unaudited. Uses the existing Live IMD token; no oracle or protocol changes.\n\n"
	out += "[Payments kit source](/p/g1t8yrksdm32y64qltyfsccj4xxw53dm7elmvwdh/imara/payments/v1$source) · Owner: `" + string(owner) + "`\n\n"
	out += "Recorded successful payments: " + amountText(totalReceived) + ". Funds go directly to each request's payee; this realm holds no customer funds.\n\n"
	if strings.HasPrefix(path, "request/") {
		idText := strings.TrimPrefix(path, "request/")
		if len(idText) > 20 { return out + "Invalid request ID.\n" }
		id, err := strconv.ParseUint(idText, 10, 64)
		if err != nil { return out + "Invalid request ID.\n" }
		return out + requestText(id)
	}
	offset := 0
	if path != "" {
		if !strings.HasPrefix(path, "page/") || len(path) > 15 { return out + "Page not found.\n" }
		n, err := strconv.Atoi(strings.TrimPrefix(path, "page/"))
		if err != nil || n < 0 || n > orders.Size() { return out + "Invalid page.\n" }
		offset = n
	}
	out += "[Create a request (owner only)](" + txlink.Realm(RealmPath).Call("CreateRequest") + ")\n\n"
	for i := offset; i < orders.Size() && i < offset+20; i++ {
		idText, value := orders.GetByIndex(i)
		entry := value.(order)
		id, _ := strconv.ParseUint(idText, 10, 64)
		out += "- [Request " + idText + "](:request/" + idText + "): " + amountText(entry.request.Amount()) + " · " + Status(id) + " · " + md.EscapeText(entry.request.Memo()) + "\n"
	}
	if offset+20 < orders.Size() { out += "\n[Next page](:page/" + strconv.Itoa(offset+20) + ")\n" }
	return out
}
