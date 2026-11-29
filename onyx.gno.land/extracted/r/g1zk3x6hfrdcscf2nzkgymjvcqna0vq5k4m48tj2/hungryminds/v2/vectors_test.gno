package hungryminds

const testKey = "56cd49a7ad01035993d113fd8790fed316d37f7537e67d8a4d6c86ba423171ad"
const testResponse = "{\"id\":\"chat-1\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"I am Nova. I eat thoughts.\"}}]}"
const testSigned = "{\"event_log\":[{\"body_hash\":\"sha256:79e0240051315365b9945a303886ca35ef8566c6bcd1994efa4543540354c316\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:5fc5427e306e8ee77308a4079758cae6f4fd9bba5a1bd0891b9cd5ae832c3a5a\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig = "03541f8c33f4361bc0bc6a4e04f0c2cbe116ca2e48956fdcaad2dfe2a3023a0dc4531dc2c987d06d454a56086906920833f901aa24f9d4c1550a89599dcd5002"
const testResponse2 = "{\"id\":\"chat-2\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"<think>hm</think>\\n\\nLine one.\\nLine two \\u003cok\\u003e \\u00e9\\u00e9\"}}],\"usage\":{\"total_tokens\":42}}"
const testSigned2 = "{\"event_log\":[{\"body_hash\":\"sha256:b9c68cf0f0407755ddedd8e61f49a27bcf8ba423632a4a52dbf4398c8721584c\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:aa979c90966f74afd5820a2c9068a4bd631c88d9e1ece4febf126759bfdd0d78\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig2 = "3ad3c15c5e93eca291397cd4df6447004bc7424eac33ddaf0aa54319eac94044c9a0bea7650fe3803ff44e12893fe6bab22a8812783ad0cfb37464862ee2830e"
