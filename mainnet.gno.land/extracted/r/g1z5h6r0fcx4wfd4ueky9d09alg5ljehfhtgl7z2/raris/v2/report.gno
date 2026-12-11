package raris

import json "gno.land/p/onbloc/json/v0"

// RunJSON returns the decision, candidate assessments, and paid evidence for a run.
// Integers are decimal strings so clients can preserve full on-chain precision.
func RunJSON(id int64) string {
	d := runs[id]
	if d == nil {
		return "null"
	}
	result := "abstained"
	if d.choice != "" {
		result = "recommended"
	}
	doc := json.Builder().
		WriteString("run_id", number(id)).
		WriteString("owner", string(d.owner)).
		WriteString("submitted_by", string(d.signer)).
		WriteString("timestamp_unix", number(d.when)).
		WriteString("budget_ugnot", number(d.budget)).
		WriteString("spent_ugnot", number(d.spent)).
		WriteString("outcome", result).
		WriteString("recommended_strategy", d.choice).
		WriteString("risk", number(d.risk)).
		WriteString("confidence", number(d.confidence))
	doc.WriteArray("assessments", func(list *json.ArrayBuilder) {
		for _, a := range d.assessments {
			list.WriteObject(func(item *json.NodeBuilder) {
				item.WriteString("strategy", a.id).
					WriteString("result", a.reason).
					WriteString("risk", number(a.risk)).
					WriteString("confidence", number(a.confidence)).
					WriteString("score", number(a.score)).
					WriteString("pool_wrapped_reserve", number(a.wrappedReserve)).
					WriteString("pool_asset_reserve", number(a.tokenReserve))
			})
		}
	})
	doc.WriteArray("receipts", func(list *json.ArrayBuilder) {
		for _, e := range d.receipts {
			list.WriteObject(func(item *json.NodeBuilder) {
				item.WriteString("strategy", e.strategy).
					WriteString("kind", e.kind).
					WriteString("publisher", string(e.report.publisher)).
					WriteString("revision", number(e.report.revision)).
					WriteString("paid_ugnot", number(e.report.cost)).
					WriteString("score", number(e.report.value)).
					WriteString("expires_unix", number(e.report.expires)).
					WriteString("note", e.report.note)
			})
		}
	})
	return encodeReport(doc)
}

// OrderJSON returns public order terms and the recorded settlement, if any.
func OrderJSON(id int64) string {
	o := orders[id]
	if o == nil {
		return "null"
	}
	s := strategies[o.strategy]
	venue := "demo"
	limitUnit, settlementUnit := "ugnot_per_unit", "ugnot"
	if s.swapToken != "" {
		venue = "gnoswap"
		limitUnit, settlementUnit = "wugnot_total", "wugnot"
	}
	doc := json.Builder().
		WriteString("order_id", number(id)).
		WriteString("owner", string(o.owner)).
		WriteString("submitted_by", string(o.signer)).
		WriteString("strategy", o.strategy).
		WriteString("venue", venue).
		WriteString("side", o.side).
		WriteString("status", orderStatus(o)).
		WriteString("units", number(o.units)).
		WriteString("limit", number(o.limit)).
		WriteString("limit_unit", limitUnit).
		WriteString("expires_unix", number(o.expires)).
		WriteBool("owner_approved", o.approved)
	if s.swapToken != "" {
		doc.WriteString("asset_path", s.swapToken)
	}
	if o.runID != 0 {
		doc.WriteString("research_run_id", number(o.runID))
	}
	if o.status == "filled" {
		doc.WriteString("settled_amount", number(o.settled)).
			WriteString("settled_unit", settlementUnit).
			WriteString("executor", string(o.executor))
		if s.swapToken == "" {
			doc.WriteString("fill_price_ugnot", number(o.fillPrice))
		}
	}
	return encodeReport(doc)
}

func encodeReport(doc *json.NodeBuilder) string {
	data, err := json.Marshal(doc.Node())
	if err != nil {
		panic(err)
	}
	return string(data)
}
