package orderbook

import "chain"

// Every maker/fill event carries an unambiguous pool and actual recipient.
// Legacy attributes such as PositionMigrated.to (the new price) retain their
// meaning; recipient is always an address. The caller can differ from the
// position recipient, and nested router fills name that realm as caller.
func emitBookEvent(name string, isYes, isBid bool, poolId string, recipient address, attributes ...string) {
	fields := []string{"schemaVersion", "1", "caller", callerAddr().String(),
		"recipient", recipient.String(), "isYes", boolString(isYes), "isBid", boolString(isBid), "poolId", poolId}
	fields = append(fields, attributes...)
	chain.Emit(name, fields...)
	emitBookSnapshot(poolId, isBid, callerAddr(), recipient)
	for i := 0; i+1 < len(attributes); i += 2 {
		if attributes[i] == "newPoolId" && attributes[i+1] != poolId {
			emitBookSnapshot(attributes[i+1], isBid, callerAddr(), recipient)
		}
	}
}
