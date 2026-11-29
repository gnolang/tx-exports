package ontab

import (
	"chain/runtime/unsafe"
	"strconv"
	"strings"
	"time"

	"gno.land/p/nt/markdown/sanitize/v0"
	"gno.land/p/nt/mux/v0"
)

var (
	pkgPath string // e.g. "gno.land/r/nym-scottof001/ontab/v0"
	webPath string // e.g. "/r/nym-scottof001/ontab/v0"
)

func init() {
	pkgPath = unsafe.CurrentRealm().PkgPath()
	webPath = strings.TrimPrefix(pkgPath, "gno.land")
}

func Render(path string) string {
	r := mux.NewRouter()
	r.HandleFunc("", renderHome)
	r.HandleFunc("plan/{id}", renderPlan)
	r.HandleFunc("user/{address}", renderUser)
	return r.Render(path)
}

func renderHome(res *mux.ResponseWriter, _ *mux.Request) {
	var sb strings.Builder
	sb.WriteString("# OnTab\n\n")
	sb.WriteString("**Subscriptions on gno.land.** Merchants publish plans, subscribers prepay in GNOT, and any realm can check `ontab.IsActive(planID, address)`.\n\n")
	sb.WriteString("- Payments go straight to the merchant: OnTab never holds funds.\n")
	sb.WriteString("- Renewing early never loses paid time: new periods are added to the current expiry.\n")
	sb.WriteString("- Plans are immutable: price and period can't change after launch. A merchant can only pause new subscriptions.\n\n")

	sb.WriteString("## Plans (" + strconv.Itoa(plans.Size()) + ")\n\n")
	if plans.Size() == 0 {
		sb.WriteString("No plans yet.\n\n")
	} else {
		sb.WriteString("| # | Plan | Price | Subscribers | Status |\n|--:|:--|:--|--:|:--|\n")
		plans.ReverseIterateByOffset(0, 50, func(_ string, v any) bool {
			p := v.(*plan)
			id := strconv.FormatUint(uint64(p.id), 10)
			sb.WriteString("| " + id + " | [" + sanitize.TableCell(p.name) + "](" + webPath + ":plan/" + id + ") | " +
				gnot(p.price) + " / " + duration(p.period) + " | " + strconv.Itoa(p.subscribers.Size()) + " | " + status(p.active) + " |\n")
			return false
		})
		sb.WriteString("\n")
	}

	sb.WriteString("## Create a plan\n\nPrice is in ugnot (1 GNOT = 1,000,000 ugnot), period in seconds (30 days = 2592000).\n\n")
	sb.WriteString("<gno-form exec=\"CreatePlan\">\n")
	sb.WriteString("<gno-input name=\"name\" placeholder=\"Plan name, e.g. Supporter\" required=\"true\" />\n")
	sb.WriteString("<gno-input name=\"priceUgnot\" type=\"number\" value=\"1000000\" placeholder=\"Price per period (ugnot)\" />\n")
	sb.WriteString("<gno-input name=\"periodSeconds\" type=\"number\" value=\"2592000\" placeholder=\"Period (seconds)\" />\n")
	sb.WriteString("</gno-form>\n")
	res.Write(sb.String())
}

func renderPlan(res *mux.ResponseWriter, req *mux.Request) {
	id, err := strconv.ParseUint(req.GetVar("id"), 10, 64)
	p := getPlan(id)
	if err != nil || p == nil {
		res.Write("# Plan not found\n\n[All plans](" + webPath + ")\n")
		return
	}
	ids := strconv.FormatUint(id, 10)
	var sb strings.Builder
	sb.WriteString("# " + sanitize.InlineText(p.name) + "\n\n")
	sb.WriteString("**" + gnot(p.price) + "** per " + duration(p.period) + " · " + status(p.active) + "\n\n")
	sb.WriteString("| | |\n|:--|:--|\n")
	sb.WriteString("| Plan id | " + ids + " |\n")
	sb.WriteString("| Merchant | " + p.merchant.String() + " |\n")
	sb.WriteString("| Subscribers (all time) | " + strconv.Itoa(p.subscribers.Size()) + " |\n")
	sb.WriteString("| Active now | " + strconv.Itoa(ActiveCount(id)) + " |\n")
	sb.WriteString("| Revenue | " + gnot(p.revenue) + " |\n\n")

	if p.active {
		sb.WriteString("## Subscribe\n\nSend exactly `price × periods` with the call, for example one period:\n\n")
		sb.WriteString("```\ngnokey maketx call -pkgpath " + pkgPath + " -func Subscribe \\\n  -args " + ids + " -args 1 -send " +
			strconv.FormatInt(p.price, 10) + "ugnot \\\n  -gas-fee 100000ugnot -gas-wanted 30000000 -broadcast -chainid onyx-1 \\\n  -remote https://rpc.onyx.testnets.gno.land:443 YOURKEY\n```\n\n")
	} else {
		sb.WriteString("> [!WARNING] Paused\n> The merchant paused new subscriptions. Existing ones run until they expire.\n\n")
	}

	sb.WriteString("## Use it from your realm\n\n```go\nimport \"" + pkgPath + "\"\n\nif !ontab.IsActive(" + ids + ", cur.Previous().Address()) {\n\tpanic(\"subscribers only\")\n}\n```\n\n")

	sb.WriteString("## Latest subscribers\n\n")
	if p.subscribers.Size() == 0 {
		sb.WriteString("None yet.\n")
	} else {
		now := time.Now().Unix()
		p.subscribers.IterateByOffset(0, 20, func(_ string, v any) bool {
			s := v.(*subscription)
			state := "expired"
			if s.expiresAt > now {
				state = "active, " + duration(s.expiresAt-now) + " left"
			}
			sb.WriteString("- " + s.addr.String() + ": " + state + "\n")
			return false
		})
	}
	sb.WriteString("\n[All plans](" + webPath + ")\n")
	res.Write(sb.String())
}

func renderUser(res *mux.ResponseWriter, req *mux.Request) {
	addr := address(req.GetVar("address"))
	if !addr.IsValid() {
		res.Write("# Invalid address\n")
		return
	}
	subs := SubscriptionsOf(addr)
	var sb strings.Builder
	sb.WriteString("# Tabs of " + addr.String() + "\n\n")
	if len(subs) == 0 {
		sb.WriteString("No subscriptions.\n")
	}
	now := time.Now().Unix()
	for _, s := range subs {
		state := "expired"
		if s.ExpiresAt > now {
			state = "**active**, " + duration(s.ExpiresAt-now) + " left"
		}
		sb.WriteString("- [" + sanitize.InlineText(s.PlanName) + "](" + webPath + ":plan/" + strconv.FormatUint(s.PlanID, 10) + "): " + state + ", paid " + gnot(s.Paid) + "\n")
	}
	res.Write(sb.String())
}

func status(active bool) string {
	if active {
		return "open"
	}
	return "paused"
}

// gnot formats ugnot as GNOT with up to 6 decimals.
func gnot(ugnot int64) string {
	whole := strconv.FormatInt(ugnot/1_000_000, 10)
	frac := ugnot % 1_000_000
	if frac == 0 {
		return whole + " GNOT"
	}
	f := strings.TrimRight(strconv.FormatInt(frac+1_000_000, 10)[1:], "0")
	return whole + "." + f + " GNOT"
}

// duration renders seconds as the largest sensible unit, e.g. "30 days".
func duration(s int64) string {
	units := []struct {
		secs int64
		name string
	}{{86400, "day"}, {3600, "hour"}, {60, "minute"}}
	for _, u := range units {
		if s >= u.secs && s%u.secs == 0 || s >= 2*u.secs {
			n := s / u.secs
			if n == 1 {
				return "1 " + u.name
			}
			return strconv.FormatInt(n, 10) + " " + u.name + "s"
		}
	}
	return strconv.FormatInt(s, 10) + " seconds"
}
