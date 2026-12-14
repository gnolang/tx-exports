package dkim

import (
	"encoding/hex"
	"strings"
	"testing"

	"gno.land/p/g1dz8e8jwywzx5q285pyu8kkx2yxfqfcckkun02y/rsa"
)

const (
	testRSASPKI = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA1JwD5N20gLvksGUF33kR1pqgvJdkshweaBgBam8R4m7+gVEjScX6igArcbnkbVP/AnRGvIpqE6JJpthWonUTjNz+KsVSd/RNNmaZG3NgqTyQ9vJYIoGYU+Qy947J6yveeLyW7DwuKHimkp/PSXC8l2Y2957SOeRs2yK8+3o6Uf0trp49KdS7R+3zy4v702eUz0iptZnNiIcgoswS6L06t0GrKi1Rw7tMHbnPZGKXQBIsUsjo3S5asauvFx09FPFGYyk01cxCXzPnhzD4ZQWc8SFpmpcvnLJl1Jmm1LsGs1Y8D0OL+MKvq0CJLSw0gQYyUc72qgh2US6ProetJ6GCFwIDAQAB"

	testEML1RelaxedRSA = "DKIM-Signature: v=1; a=rsa-sha256; c=relaxed/relaxed;\r\n\td=gmail.com; s=20260601;\r\n\th=from:to:subject:date:message-id;\r\n\tbh=TpbfNLgjN//Ac+kPVtF1xtMLh52cOstHA06vbpixP2w=;\r\n\tb=RehuiqxHuTIHoxzvaaKmfAvGthAuBefCFxCg6jVOatSRgNMjZzAiDXI1A54i\r\n\t+Yeqvvb8wps3rIVYMG12YgaoIj3KztTfwqYqMTvJ6KKneF8Y4PEc7AjOJc+uxtQ5S1koZfMLkSC62QxYUmG1oMFzM1NSdYaHmfkZnMLiIV98TCpuQyV88/AMORRmqqwXf3ajgJonIIOvltQWow2/tb/izpwI2YalKOMRu7/Usy494tTt4k36ENLci8BAfaPMpD/BfH23S6yI/6y5sOK3ejQivjUMjVZsQ/GInHU6opyJGIkfESFW5OxRc+tDmltfhtsCVPvzgkWc7e+2QL6v15I7SA==\r\nFrom: \"Alice Builder\" <Alice.Builder@Gmail.COM>\r\nTo: recovery@signet.gno.land\r\nSubject: SIGNET-RECOVER acct-1 04aabbcc\r\nDate: Mon, 14 Dec 2026 09:00:00 +0000\r\nMessage-ID: <rec-001@mail.gmail.com>\r\n\r\nSignet   recovery   request   \r\nAccount: acct-1  \r\n\r\n\r\n"

	testEML2SimpleRSA = "DKIM-Signature: v=1; a=rsa-sha256; c=simple/simple; d=proton.me; s=protonmail; h=from:subject:date; bh=JMXK92eowuFpemjI14rL9V8Q6aaedFg1CFDYG7J8kxs=; b=fULC7PumjL9ROdOm73Y33LVt1Dfx9LWtQfSUgoKGNF9L7MZC/DgXGAR8kDrCrSbAZZ62kGoGq12RHsOPUHV0dNQI+gE9EtdV+dWZw6jZYxj5oso0xBhmlFvA4zeO5IOVJ5a2oN03KBugsqm9qRIQXye1tUux1SNV+3yxS2WHxY1GRE258c47VQMQgamK00IqrkGaHt2Ma/gnGnSmxZddeXUZtVHgbuvdG01z4cpkuEGNLI4gw72ApeQbStH0FX982Kw3pm6lqpF9eCx0g10vqEWsrstS/9DIeMtskSRawJZNt+9AQwgPwjRdszXLZIJniUFE45CS5uXPKSnXvSrDuQ==\r\nFrom: bob@proton.me\r\nSubject: SIGNET-RECOVER acct-2 deadbeef\r\nDate: Mon, 14 Dec 2026 09:05:00 +0000\r\n\r\nRecover my Signet Passkey vault.\r\n"

	testEd25519PubHex = "750948789d2fa3d3956cb9f4bee7696e1c9c93098fcda50c8d85be36b49524e2"
	testEML3Ed25519   = "DKIM-Signature: v=1; a=ed25519-sha256; c=relaxed/relaxed; d=fastmail.com; s=ed1; h=from:subject; bh=kqwP6NE7Chp0cyMAAi+UvPD3+Bt97ppVLjCQkAoiwv4=; b=IvOWOgjtiB3UjCUaMWpA6DE/0G3X273CTAtoYapF5OhKDf9SarofF/42Cswmubg/975OYxD9QLaewMYRrMAUAA==\r\nFrom: carol@fastmail.com\r\nSubject: SIGNET-RECOVER acct-3 cafebabe\r\n\r\nEd25519 DKIM test\r\n"
)

func loadTestRSAPub(t *testing.T) PublicKey {
	pk, err := rsa.ParseSPKIPublicKeyBase64(testRSASPKI)
	if err != nil {
		t.Fatalf("ParseSPKIPublicKeyBase64 failed: %v", err)
	}
	return PublicKey{
		Algorithm: "rsa-sha256",
		Modulus:   pk.N,
		Exponent:  pk.E,
	}
}

func TestVerifyDKIMRelaxedSimpleAndEd25519(t *testing.T) {
	rsaPub := loadTestRSAPub(t)

	// 1. Folded Gmail-style relaxed/relaxed RSA-2048
	v1, err := VerifyEmail(testEML1RelaxedRSA, "gmail.com", "20260601", rsaPub)
	if err != nil {
		t.Fatalf("VerifyEmail relaxed/relaxed RSA-2048 failed: %v", err)
	}
	if v1.FromAddr != "alice.builder@gmail.com" {
		t.Fatalf("unexpected FromAddr: %q", v1.FromAddr)
	}
	if v1.Subject != "SIGNET-RECOVER acct-1 04aabbcc" {
		t.Fatalf("unexpected Subject: %q", v1.Subject)
	}
	if v1.Domain != "gmail.com" || v1.Selector != "20260601" {
		t.Fatalf("unexpected domain/selector: %s / %s", v1.Domain, v1.Selector)
	}

	// 2. Proton-style simple/simple RSA-2048
	v2, err := VerifyEmail(testEML2SimpleRSA, "proton.me", "protonmail", rsaPub)
	if err != nil {
		t.Fatalf("VerifyEmail simple/simple RSA-2048 failed: %v", err)
	}
	if v2.FromAddr != "bob@proton.me" || v2.Subject != "SIGNET-RECOVER acct-2 deadbeef" {
		t.Fatalf("unexpected v2 fields: %+v", v2)
	}

	// 3. Fastmail-style RFC 8463 ed25519-sha256
	edBytes, err := hex.DecodeString(testEd25519PubHex)
	if err != nil {
		t.Fatalf("hex decode failed: %v", err)
	}
	edPub := PublicKey{Algorithm: "ed25519-sha256", Ed25519Pub: edBytes}
	v3, err := VerifyEmail(testEML3Ed25519, "fastmail.com", "ed1", edPub)
	if err != nil {
		t.Fatalf("VerifyEmail ed25519-sha256 failed: %v", err)
	}
	if v3.FromAddr != "carol@fastmail.com" {
		t.Fatalf("unexpected v3 FromAddr: %q", v3.FromAddr)
	}
}

func TestDKIMAdversarialTampering(t *testing.T) {
	rsaPub := loadTestRSAPub(t)

	// 1. Tamper 1 character in Subject (attacker tries to swap recovery pubkey!)
	badSubj := strings.Replace(testEML1RelaxedRSA, "04aabbcc", "04aabbcd", 1)
	if _, err := VerifyEmail(badSubj, "gmail.com", "20260601", rsaPub); err == nil {
		t.Fatalf("tampered Subject must fail DKIM verification")
	}

	// 2. Tamper From address
	badFrom := strings.Replace(testEML1RelaxedRSA, "Alice.Builder@Gmail.COM", "Evil.Attacker@Gmail.COM", 1)
	if _, err := VerifyEmail(badFrom, "gmail.com", "20260601", rsaPub); err == nil {
		t.Fatalf("tampered From must fail DKIM verification")
	}

	// 3. Tamper Body content (bh= mismatch)
	badBody := strings.Replace(testEML1RelaxedRSA, "acct-1", "acct-9", 1)
	if _, err := VerifyEmail(badBody, "gmail.com", "20260601", rsaPub); err == nil {
		t.Fatalf("tampered Body must fail DKIM verification")
	}

	// 4. Duplicate From header injection attack (unsigned extra From prepended)
	dupFrom := "From: victim@gmail.com\r\n" + testEML1RelaxedRSA
	if _, err := VerifyEmail(dupFrom, "gmail.com", "20260601", rsaPub); err == nil {
		t.Fatalf("injected duplicate unsigned From header must be rejected")
	}

	// 5. Reject l= body-length truncation tag
	withL := strings.Replace(testEML2SimpleRSA, "c=simple/simple;", "c=simple/simple; l=10;", 1)
	if _, err := VerifyEmail(withL, "proton.me", "protonmail", rsaPub); err == nil {
		t.Fatalf("l= body-length tag must be rejected")
	}

	// 6. Wrong domain / selector
	if _, err := VerifyEmail(testEML1RelaxedRSA, "evil.com", "20260601", rsaPub); err == nil {
		t.Fatalf("wrong expectedDomain must fail")
	}
	if _, err := VerifyEmail(testEML1RelaxedRSA, "gmail.com", "wrongsel", rsaPub); err == nil {
		t.Fatalf("wrong expectedSelector must fail")
	}
}
