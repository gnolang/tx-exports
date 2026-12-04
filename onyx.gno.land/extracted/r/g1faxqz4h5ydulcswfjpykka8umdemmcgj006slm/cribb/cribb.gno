// Package cribb (realm) is the stateful layer of Cribb Finance: isolated GNOT
// lending markets against GRC20 collateral.
//
// MILESTONE 02 - UNAUDITED. NOT PRODUCTION READY. NOT DEPLOYED.
// See ARCHITECTURE.md, SECURITY_NOTES.md and BUILD_STATUS.md.
package cribb

// initialAdmin is the namespace owner. Only the namespace owner can deploy a
// realm under /r/<namespace>/, so the deployer and this address coincide; using
// the constant avoids depending on an init-time caller API that could not be
// verified. The administrator can be changed only by the administrator via
// ProposeAdmin + AcceptAdmin.
var initialAdmin = address("g1faxqz4h5ydulcswfjpykka8umdemmcgj006slm")

var eng *Engine

func init() {
        eng = newEngine(initialAdmin)
}