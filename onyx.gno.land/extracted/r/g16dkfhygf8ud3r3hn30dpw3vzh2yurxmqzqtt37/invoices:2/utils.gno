package invoices

import (
	ivc "gno.land/p/g16dkfhygf8ud3r3hn30dpw3vzh2yurxmqzqtt37/invoice/v0"
)

func mustGet(id uint64) *Invoice {
	v := invoices.Get(key(id))
	if v == nil {
		panic("invoices: no such invoice")
	}
	return v.(*Invoice)
}

func clone(inv Invoice) Invoice {
	inv.PayTo = append([]address(nil), inv.PayTo...)
	inv.PayBps = append([]uint16(nil), inv.PayBps...)
	if inv.Payers != nil {
		inv.Payers = append([]address(nil), inv.Payers...)
	}
	if inv.Details != nil {
		d := make(map[string]string, len(inv.Details))
		for k, v := range inv.Details {
			d[k] = v
		}
		inv.Details = d
	}
	return inv
}

// assertWellFormed holds for any version: shape and size, not policy.
func assertWellFormed(inv Invoice) {
	switch {
	case !inv.Merchant.IsValid():
		panic("invoices: invalid merchant")
	case inv.Denom == "":
		panic("invoices: denom required")
	case inv.Amount <= 0:
		panic("invoices: amount must be positive")
	case inv.MinPay <= 0 || inv.MinPay > inv.Amount:
		panic("invoices: min pay must be within 1..amount")
	case inv.Paid < 0 || inv.Paid > inv.Amount:
		panic("invoices: paid must be within 0..amount")
	case inv.DeadlineKind > DeadlineTime:
		panic("invoices: unknown deadline kind")
	case inv.FeeMode > FeeOUR:
		panic("invoices: unknown fee mode")
	case inv.ProtocolBps > MaxProtocolBps:
		panic("invoices: protocol fee above the permanent cap")
	case inv.OperatorBps > OperatorFeeCeiling:
		panic("invoices: operator fee above the permanent cap")
	case int(inv.ProtocolBps)+int(inv.OperatorBps) > MaxBps:
		panic("invoices: fees above 100%")
	case inv.OperatorBps > 0 && !inv.Operator.IsValid():
		panic("invoices: operator fee needs an operator address")
	}
	ivc.ValidatePayees(inv.PayTo, inv.PayBps)
	ivc.ValidatePayers(inv.Payers)
	ivc.ValidateDetails(inv.Details)
}
