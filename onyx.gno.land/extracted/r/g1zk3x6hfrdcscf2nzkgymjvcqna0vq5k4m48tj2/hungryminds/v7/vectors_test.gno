package hungryminds

const testKey = "56cd49a7ad01035993d113fd8790fed316d37f7537e67d8a4d6c86ba423171ad"
const testResponse = "{\"id\":\"chat-1\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"I am Nova. I eat thoughts.\"}}]}"
const testSigned = "{\"event_log\":[{\"body_hash\":\"sha256:f6f0ac2e34b52066144882ad73857fb38352cf86985a936c76a627a3dd075baf\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:5fc5427e306e8ee77308a4079758cae6f4fd9bba5a1bd0891b9cd5ae832c3a5a\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig = "aba93c199bbe8e9048803a4caf1b69c7f03d3ae75ca0bd242b688de52478648fb07945462ba06ab7e2ec4738f2ebf34564f878acee006bc80013358894c5a301"
const testResponse2 = "{\"id\":\"chat-2\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"<think>hm</think>\\n\\nLine one.\\nLine two \\u003cok\\u003e \\u00e9\\u00e9\"}}],\"usage\":{\"total_tokens\":42}}"
const testSigned2 = "{\"event_log\":[{\"body_hash\":\"sha256:e04699b999bcbef7bd30f679a847bbcff034f818be58797b8263c423d7533c19\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:aa979c90966f74afd5820a2c9068a4bd631c88d9e1ece4febf126759bfdd0d78\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig2 = "5ef7686c320be314e4bf22eccd6fe5024fe9bb0cb2ad9fd89173d8ca29b70f5c1b59fff3cc65af202c2576855458015cb15818aa0e627c9c6329af148cd29a00"
