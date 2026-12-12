package receipt

import (
	"encoding/hex"
	"strings"
	"testing"
)

const (
	phalaKey      = "c9bd1a9c235cfffbd07d71fb5d9ea5f51d50fe1edb937f1189ab0e771722f34e"
	phalaSigned   = "{\"api_version\":\"aci/1\",\"chat_id\":\"req_9e005714b4d77620516ddff9af330351\",\"endpoint\":\"/v1/chat/completions\",\"event_log\":[{\"body_hash\":\"sha256:d4d5fbd488331e443488edde4411e74ab871633f9134f2e38d61045fd8a6d690\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:894150768b78d5df0013432e21bd030ce9c73818c6776ff5a65646571b385f2c\",\"type\":\"middleware.forwarded\"},{\"target_route_id\":\"phala-350:qwen/qwen3.8-27b\",\"type\":\"route.selected\"},{\"body_hash\":\"sha256:de888af9c798651cf7b26002d288a4015c699ca2449d4c1f8f7b63588cd76672\",\"type\":\"request.forwarded\"},{\"model_id\":\"qwen/qwen3.8-27b\",\"required\":true,\"result\":\"verified\",\"session_id\":\"2f24949477014a0dbedc2073f93011aff3d2e8e70f38b836945945d96ec324b0\",\"type\":\"upstream.verified\"},{\"body_hash\":\"sha256:473afd144e6d4ee8e382fb9cf4067b50b3ab65c8516c0218b921b8a28695be04\",\"type\":\"response.received\"},{\"body_hash\":\"sha256:d8cbece59899c9df3281d676c40ef3cab861bf2d546699f326f0eaf40fcd582e\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\",\"method\":\"POST\",\"model\":\"qwen/qwen3.8-27b\",\"receipt_id\":\"rcpt-c2c6b428a4945387ee1f9020\",\"served_at\":1795933796,\"workload_keyset_digest\":\"sha256:c34f925a1a15d98bc9c3a192289a89153b05f79726828b54d87782e871879253\"}"
	phalaSig      = "973d0b5a6d59398f29af8697c3473ae111ed1210b13c9836f162b6017fbfa284679022140be9f1ab5dde760f5611cd34cead6f721f1de74852c422b15b885c06"
	phalaRequest  = "d4d5fbd488331e443488edde4411e74ab871633f9134f2e38d61045fd8a6d690"
	phalaResponse = "d8cbece59899c9df3281d676c40ef3cab861bf2d546699f326f0eaf40fcd582e"
)

func TestARealPhalaReceiptVerifiesOnChain(t *testing.T) {
	key, _ := hex.DecodeString(phalaKey)
	ra := strings.Index(phalaSigned, "sha256:"+phalaRequest)
	sa := strings.Index(phalaSigned, "sha256:"+phalaResponse)
	if err := Verify(key, phalaSigned, phalaSig, phalaRequest, ra, phalaResponse, sa); err != nil {
		t.Fatal(err)
	}
	if err := Verify(key, phalaSigned+" ", phalaSig, phalaRequest, ra, phalaResponse, sa); err != ErrForged {
		t.Fatalf("an edited receipt must be forged, got %v", err)
	}
	if err := Verify(key, phalaSigned, phalaSig, phalaRequest, sa, phalaResponse, sa); err != ErrNoRequest {
		t.Fatalf("the request hash must sit at its own offset, got %v", err)
	}
}
