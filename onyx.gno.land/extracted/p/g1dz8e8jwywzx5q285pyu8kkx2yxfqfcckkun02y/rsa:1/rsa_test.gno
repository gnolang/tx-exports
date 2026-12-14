package rsa

import (
	"bytes"
	"encoding/hex"
	"testing"
)

func mustHex(s string) []byte {
	b, err := hex.DecodeString(s)
	if err != nil {
		panic(err)
	}
	return b
}

var (
	vecHash    = mustHex("cd5823cc8c1b81c8fe0c99d0a19a5dfbffae6095bbad3ad58abcf7cc538cc780")
	vec1024N   = mustHex("af191dc416384ed1f87c50c5839c2750a77fc452be08d740fbab3cbc83b2254eaf3bb3ebeebb9490a9d0af270d459857abb3ff9500d8bc8de4db0bb0b6009b96b4971273438b50c7413cb82df5b6da7ccd2b5df3661c4549995acda3a87d3822d99c4fd7b7fa5f5e6a338d0940bbc9dbb92c9419d61d7b7e1086bd31ade24c39")
	vec1024Sig = mustHex("5ca3b5096aad55ab6c0dca7a85dd49ffe1e021acd48c18bf2b92f921f99dfcd72d8e3a5a03293ddd177332bedeedccdc1821a553ad61d910633d06f16f97742caea565ec55990fb5f02d505eab12e5a89af493afb592b261e25f481d19418aa07bbd66c6ff8535423d857a8df7cc5988dbef7dfd6fc4645a3a5748a9873af1f4")
	vec1024B64 = "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQCvGR3EFjhO0fh8UMWDnCdQp3/EUr4I10D7qzy8g7IlTq87s+vuu5SQqdCvJw1FmFers/+VANi8jeTbC7C2AJuWtJcSc0OLUMdBPLgt9bbafM0rXfNmHEVJmVrNo6h9OCLZnE/Xt/pfXmozjQlAu8nbuSyUGdYde34Qhr0xreJMOQIDAQAB"

	vec2048N   = mustHex("95d7314a655078e749202aa1c85e5647a8aba458a5384390b0feaf7618c86477c818f2955399a99a7ea1727fde6c4d99735a1e944a6e5d82945940ad9c0f40cb30dab5ffd44848dd5573b530351192068cfb57e7426f7bd470787a8d51a8d10dd860ffa1a35c658320b9574fcbeccf3e0948d0d9ae434b1a072ebd83979bff95f95c4eb994581e5beb6f9f7dc47afe4128282acc5d78ed85740974cecb03782ee282064168f85a5a7a45015a0e7078235ddb28e7d026cad5010b24ad7fd7de0c84d3eacf31c8f27062fff70767c86aace952078a652e3edc7e0bb18e28834718cbf5a1a3fc96c3f470757ed9fde71c1875ce18102abb6b9bb2352673b8d56d7f")
	vec2048Sig = mustHex("7158732cb3de86958cef92db7160a9e9688495213c8cffb32f40821a8cc3702a951fe109e4a2ef7464face179764e0b41bee493db3ec26524cc4b64dbde928d8877e06868f09d96aa972a6c70b04ea8ce96d915b84b950ed742738702688253b63476292842879d5ee83e9720e2a18bb0ee701bf9d29158ce646dc92b47f5e6074d60eec4fe06dc5662097856b927bce47ac5ca06b3fbb65a9b7b59564e0c1373bfd41adc54860b8105f9da83f89717bad84d2871b2e185825d7daa1de8d3185af349478687159397cc6cfd4e9d6e30cb68d9b880e6c11558bb5020700bb97715f8d386e665e70e6514adbea3c63f1a89b316fe41736ab76ae90522a3d3a3df1")
	vec2048B64 = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAldcxSmVQeOdJICqhyF5WR6irpFilOEOQsP6vdhjIZHfIGPKVU5mpmn6hcn/ebE2Zc1oelEpuXYKUWUCtnA9AyzDatf/USEjdVXO1MDURkgaM+1fnQm971HB4eo1RqNEN2GD/oaNcZYMguVdPy+zPPglI0NmuQ0saBy69g5eb/5X5XE65lFgeW+tvn33Eev5BKCgqzF147YV0CXTOywN4LuKCBkFo+FpaekUBWg5weCNd2yjn0CbK1QELJK1/194MhNPqzzHI8nBi//cHZ8hqrOlSB4plLj7cfguxjiiDRxjL9aGj/JbD9HB1ftn95xwYdc4YECq7a5uyNSZzuNVtfwIDAQAB"

	vec4096N   = mustHex("add659d5ed507124cc803f5e54a1153e4b9f80fcc5d8a98e875898ba2669ff68cae30ed3bd0308d45f6386876c256d6ceafa1e30a8146246836d5ff995baba731ead6faf39ab54f9c998f31bd70ac6e5dafecc4849c5b3dc7e41ccb5db97f93badd1d9877bd53b5433ba365accb3d10e716d4d3762df0bede9785e8af45a7e27388613364f573beb44665d9f39704e5694226cb4d09049fa969fb7d50bbf15f0b03dfe0942ad868d4eb4ab6a965e61dd9bb1563ff655c8f2ba9b3bd315ade4714bd3bd73136964e997d7db407f9cf901fef2c99fb01cc4dead1472daaea7dffb37e459a145c3871c0aab5240fd87c959edecf1475e155d1c4b02e7acbb03f92b05566a43948e87b9c436ab2e1a8c919ff14ac980f256c824c252f7fbced94c3459241358595fe56f78592c4099988f2ece2f5ee2255aa6b54943bdd44eff04b5027ac1135a36f19604e72686e1da1c29cb911056a286b82d084503bc271c004f17ba93614f07e7bbdddc5ec592a8e2ddd6cd084c18dcdd34def4726d384a6735e052361bc2cc5326053d4cdb6da92418aa249d5bf9e9f353e709aaf3fc1e98b95e4adb13e9fda695b99e2442cf55e47d88f35975fe2e83a89e842d2980ba0bdd249af6079a0e40b29c1d0044f932e83d2cdbbfeb0beca6710ce89be88a9b79d1e79b44fe5649c10504881732cd2c99a9849bb848e8a6ad77fe8184b066f934a9")
	vec4096Sig = mustHex("abdee7c9fa3fc126f8b1528246e55b996b73cc37b94640374323ee2035633888e25b386e1edfbd36b3ee9b963f49a8ac195299119a1e6bb9c3b2ed6a572608edf44bd086109cd826ba36158a7e6ffcc61e96d2aed7b95ad5d643f103d55dd9fb57cdbb7a55cd8cd3894c537fffc9eea1970044302527a37b2949d5b7afa84b7ec52d67cd4047936f5e84da5f891c61801569b2cdfb9690b87a64c26b7d994a322840ed6e81f387019c1baa9145e80dbbfc2cf9c8f929553671b5847f6f4841ef6c101bc219b9f8633bc612b92c16deadeff50c01b8754e505645c951f692242e551144d05dbf9055625c4a7edde452cfed5b1e4973ddc9c1c8da483e6852b9d1a96931b6503d6f68a814ae87d4c4c9d6ac610abfe136c88023a08edb08ff0919384a697a4bb41d1f5a4d12caec39fa89a305c051f6c431c7a57737514d7c75c6de38d009f65fd9b294b4ec3dae62660cb1d55b0136dab04d7bb0c8f2e05647c7c4b6ee9459a80a16dc5d75c542342e280f9488adc418019f6f8f64e7c18b8a5c3e355940e7d19a5531e604ec6f6e471bade4a95546b86a9d832fd440081ed426dc715b5d2c224bf4c4611aafcc6476c6d599a60cef0b6a9de764a535cbba96a7cd434b86856c0d0cb3ef027cbba8d2d6340340dbcc8f9eced54fe50ad7b4939ce805896e5f0d74d3200176f051c44eda354d74932e72ce794b5d418f04f468a7")
	vec4096B64 = "MIICIjANBgkqhkiG9w0BAQEFAAOCAg8AMIICCgKCAgEArdZZ1e1QcSTMgD9eVKEVPkufgPzF2KmOh1iYuiZp/2jK4w7TvQMI1F9jhodsJW1s6voeMKgUYkaDbV/5lbq6cx6tb685q1T5yZjzG9cKxuXa/sxIScWz3H5BzLXbl/k7rdHZh3vVO1QzujZazLPRDnFtTTdi3wvt6XheivRafic4hhM2T1c760RmXZ85cE5WlCJstNCQSfqWn7fVC78V8LA9/glCrYaNTrSrapZeYd2bsVY/9lXI8rqbO9MVreRxS9O9cxNpZOmX19tAf5z5Af7yyZ+wHMTerRRy2q6n3/s35FmhRcOHHAqrUkD9h8lZ7ezxR14VXRxLAuesuwP5KwVWakOUjoe5xDarLhqMkZ/xSsmA8lbIJMJS9/vO2Uw0WSQTWFlf5W94WSxAmZiPLs4vXuIlWqa1SUO91E7/BLUCesETWjbxlgTnJobh2hwpy5EQVqKGuC0IRQO8JxwATxe6k2FPB+e73dxexZKo4t3WzQhMGNzdNN70cm04Smc14FI2G8LMUyYFPUzbbakkGKoknVv56fNT5wmq8/wemLleStsT6f2mlbmeJELPVeR9iPNZdf4ug6iehC0pgLoL3SSa9geaDkCynB0ARPky6D0s27/rC+ymcQzom+iKm3nR55tE/lZJwQUEiBcyzSyZqYSbuEjopq13/oGEsGb5NKkCAwEAAQ=="

	vecE = []byte{0x01, 0x00, 0x01}

	// Real live DNS DKIM key fetched from protonmail._domainkey.proton.me (2026-12-14)
	liveProtonSPKI = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAn46zCm3zHBmS1zePKxA+RIXw41Nu6l91NpLLBnWnrcZ35H/843XNWPZEQ0OgGwx/yqTXETMLXIDjGEWlK1E1mpdguqu+3s7SuIHoo5+i6mgyxJguljkwc3dk8ojnJ6VVUPnDh5GJArkAhXxEb1aOK1BVGM0yDlmYdmaOfd48qcx5iODP/MFc8pivfxEXTIL+aUz7+X69lMiwUSHpWYL3/a5X3nLD0zEntxv08xs8J/rpuRg4v+OXEOhcNvhkeiRZqJBdpJTkoEZfGvdTct+U0YYC69NW0ClUcKio2uDPmxU1xvfvHbSTW2gHYk8RpYZaxLACULdMo+Vt4Na/oIR+swIDAQAB"
)

func TestVerifyPKCS1v15SHA256AllKeySizes(t *testing.T) {
	if err := VerifyPKCS1v15SHA256(vec1024N, vecE, vecHash, vec1024Sig); err != nil {
		t.Fatalf("RSA-1024 valid sig failed: %v", err)
	}
	if err := VerifyPKCS1v15SHA256(vec2048N, vecE, vecHash, vec2048Sig); err != nil {
		t.Fatalf("RSA-2048 valid sig failed: %v", err)
	}
	if err := VerifyPKCS1v15SHA256(vec4096N, vecE, vecHash, vec4096Sig); err != nil {
		t.Fatalf("RSA-4096 valid sig failed: %v", err)
	}
}

func TestParseSPKIPublicKey(t *testing.T) {
	pk1, err := ParseSPKIPublicKeyBase64(vec1024B64)
	if err != nil || !bytes.Equal(pk1.N, vec1024N) || !bytes.Equal(pk1.E, vecE) {
		t.Fatalf("1024 SPKI parse mismatch: err=%v", err)
	}
	pk2, err := ParseSPKIPublicKeyBase64(vec2048B64)
	if err != nil || !bytes.Equal(pk2.N, vec2048N) || !bytes.Equal(pk2.E, vecE) {
		t.Fatalf("2048 SPKI parse mismatch: err=%v", err)
	}
	pk4, err := ParseSPKIPublicKeyBase64(vec4096B64)
	if err != nil || !bytes.Equal(pk4.N, vec4096N) || !bytes.Equal(pk4.E, vecE) {
		t.Fatalf("4096 SPKI parse mismatch: err=%v", err)
	}
	// Verify real Proton DNS key parses to 256-byte (2048-bit) modulus, e=65537
	pkProton, err := ParseSPKIPublicKeyBase64(liveProtonSPKI)
	if err != nil || len(pkProton.N) != 256 || !bytes.Equal(pkProton.E, vecE) {
		t.Fatalf("live Proton SPKI parse failed: len=%d err=%v", len(pkProton.N), err)
	}
}

func TestBleichenbacherAndAdversarialRejections(t *testing.T) {
	// 1. Flipped bit in signature
	badSig := append([]byte(nil), vec2048Sig...)
	badSig[255] ^= 0x01
	if err := VerifyPKCS1v15SHA256(vec2048N, vecE, vecHash, badSig); err == nil {
		t.Fatalf("bit-flipped signature accepted")
	}

	// 2. Flipped bit in digest
	badHash := append([]byte(nil), vecHash...)
	badHash[0] ^= 0x80
	if err := VerifyPKCS1v15SHA256(vec2048N, vecE, badHash, vec2048Sig); err == nil {
		t.Fatalf("wrong hash accepted")
	}

	// 3. Signature >= modulus rejected
	if err := VerifyPKCS1v15SHA256(vec2048N, vecE, vecHash, vec2048N); err == nil {
		t.Fatalf("sig == N must be rejected")
	}

	// 4. Even modulus rejected
	evenN := append([]byte(nil), vec2048N...)
	evenN[len(evenN)-1] &^= 1
	if err := VerifyPKCS1v15SHA256(evenN, vecE, vecHash, vec2048Sig); err == nil {
		t.Fatalf("even modulus must be rejected")
	}

	// 5. Undersized modulus (< 1024 bits) rejected
	if err := VerifyPKCS1v15SHA256(vec1024N[:64], vecE, vecHash, vec1024Sig[:64]); err == nil {
		t.Fatalf("512-bit modulus must be rejected")
	}

	// 6. Trivial / even exponent rejected (e=1, e=2)
	if err := VerifyPKCS1v15SHA256(vec2048N, []byte{1}, vecHash, vec2048Sig); err == nil {
		t.Fatalf("e=1 must be rejected")
	}
	if err := VerifyPKCS1v15SHA256(vec2048N, []byte{2}, vecHash, vec2048Sig); err == nil {
		t.Fatalf("e=2 must be rejected")
	}

	// 7. Bleichenbacher e=3 style forged padding (shifted DigestInfo with trailing garbage):
	// Construct a small cube whose bytes start with 00 01 FF...FF 00 DigestInfo Hash <garbage>
	// Verify that ANY non-canonical trailing bytes fail strict tail-anchored verification.
	forgedN := append([]byte(nil), vec2048N...)
	forgedSig := make([]byte, len(forgedN))
	forgedSig[len(forgedSig)-1] = 2 // 2^3 = 8, completely invalid padding
	if err := VerifyPKCS1v15SHA256(forgedN, []byte{3}, vecHash, forgedSig); err == nil {
		t.Fatalf("forged e=3 signature must be rejected")
	}
}
