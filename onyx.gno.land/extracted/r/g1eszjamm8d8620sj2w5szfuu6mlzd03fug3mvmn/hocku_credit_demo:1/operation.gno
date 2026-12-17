package hocku_credit_demo

import (
	"chain"
	"strings"
)

var operationHeights = make(map[string]int64)

func validRequestID(id string) bool {
	if len(id) != 42 || !strings.HasPrefix(id, "hocku:") {
		return false
	}
	for i := 6; i < len(id); i++ {
		c := id[i]
		switch i {
		case 14, 19, 24, 29:
			if c != '-' {
				return false
			}
		default:
			if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
				return false
			}
		}
	}
	return true
}

func operationKey(caller address, requestID string) string {
	return caller.String() + ":" + requestID
}

func checkRequest(caller address, requestID string) {
	if !validRequestID(requestID) {
		panic("invalid_request_id")
	}
	if operationHeights[operationKey(caller, requestID)] != 0 {
		panic("request_already_committed")
	}
}

func recordOperation(caller address, method, resourceID, requestID string, height int64) {
	operationHeights[operationKey(caller, requestID)] = height
	chain.Emit("HockuOperation", "request_id", requestID, "caller", caller.String(),
		"method", method, "resource_id", resourceID)
}

// GetOperationHeightJSON locates the event in the block. Looking up another
// signer does not grant authority, and reusing their ID cannot consume theirs.
func GetOperationHeightJSON(caller address, requestID string) string {
	if !validRequestID(requestID) {
		return "null"
	}
	if height := operationHeights[operationKey(caller, requestID)]; height > 0 {
		return quoteInt(height)
	}
	return "null"
}
