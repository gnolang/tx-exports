package hungryminds

const testKey = "56cd49a7ad01035993d113fd8790fed316d37f7537e67d8a4d6c86ba423171ad"
const testResponse = "{\"id\":\"chat-1\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"I am Nova. I eat thoughts.\"}}]}"
const testSigned = "{\"event_log\":[{\"body_hash\":\"sha256:6c75a58ea82d545774f661a0f59b6ffde50232b8d19cfe276fde275cda0a577d\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:5fc5427e306e8ee77308a4079758cae6f4fd9bba5a1bd0891b9cd5ae832c3a5a\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig = "a74b8bc42f22fccb311ab86defead8c9419a4b60b164c81f87d5d6e561cb0630e5d6e43435f5fad975ed9b16e5376c443f08c52a07f261e16f8d6336ac02c50f"
const testResponse2 = "{\"id\":\"chat-2\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"<think>hm</think>\\n\\nLine one.\\nLine two \\u003cok\\u003e \\u00e9\\u00e9\"}}],\"usage\":{\"total_tokens\":42}}"
const testSigned2 = "{\"event_log\":[{\"body_hash\":\"sha256:22da2e4f0f67e811925358cc316155d969cb00bad550877f88630af987f18087\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:aa979c90966f74afd5820a2c9068a4bd631c88d9e1ece4febf126759bfdd0d78\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig2 = "620996db257c214c8e19156d657e9745cd9876c735b5c2b35c3e083d387dd43d2664c04dc3b2ec6a283a85201fd2211e9cde51e9afd17e18332cd5daa2d4d80a"
