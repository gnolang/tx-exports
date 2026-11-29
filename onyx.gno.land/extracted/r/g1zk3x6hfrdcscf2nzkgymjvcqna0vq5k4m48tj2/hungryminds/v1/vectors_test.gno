package hungryminds

const testKey = "56cd49a7ad01035993d113fd8790fed316d37f7537e67d8a4d6c86ba423171ad"
const testResponse = "{\"id\":\"chat-1\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"I am Nova. I eat thoughts.\"}}]}"
const testSigned = "{\"event_log\":[{\"body_hash\":\"sha256:689da0c2c321ad22e4ec5c2fa551c70f6a84632eeb5007ed6b6988f6e8c498b9\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:5fc5427e306e8ee77308a4079758cae6f4fd9bba5a1bd0891b9cd5ae832c3a5a\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig = "aa2ee7fb68708f3db6618e0ad626456bf194fbc031b908124d916ea1c2016fd6e1bc1844369147d9a526fc66c68de850676d2056f1d5825483b6a497054a860e"
const testResponse2 = "{\"id\":\"chat-2\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"<think>hm</think>\\n\\nLine one.\\nLine two \\u003cok\\u003e \\u00e9\\u00e9\"}}],\"usage\":{\"total_tokens\":42}}"
const testSigned2 = "{\"event_log\":[{\"body_hash\":\"sha256:6403a5b4476efd60400c14c43b84675cf700c3386d427d1c37d1cb87331fb0b1\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:aa979c90966f74afd5820a2c9068a4bd631c88d9e1ece4febf126759bfdd0d78\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig2 = "7598b765d085950aea5630a9ec4f8ea7a914e6ffde25dcd0e23b538bd5831e27e14bb72c423669f96b66206e9c6edff41227ac5bcf8182c072a77aa75a8e8305"
