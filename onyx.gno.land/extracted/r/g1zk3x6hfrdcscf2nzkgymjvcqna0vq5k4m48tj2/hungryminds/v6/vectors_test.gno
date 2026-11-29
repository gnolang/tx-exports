package hungryminds

const testKey = "56cd49a7ad01035993d113fd8790fed316d37f7537e67d8a4d6c86ba423171ad"
const testResponse = "{\"id\":\"chat-1\",\"choices\":[{\"message\":{\"role\":\"assistant\",\"content\":\"I am Nova. I eat thoughts.\"}}]}"
const testSigned = "{\"event_log\":[{\"body_hash\":\"sha256:75212dc3973458aa21e525d56a050d37603ccd698e035bdfed0d6cf5987e4a98\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:5fc5427e306e8ee77308a4079758cae6f4fd9bba5a1bd0891b9cd5ae832c3a5a\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig = "46d10af8a6cdac067bb123b9b85e35da632b01b34dd7e341eb95419d525b2bd96fc075468188339b15d750097a8c815c3a4c639b6c84f2759b44b1487659b603"
const testResponse2 = "{\"id\":\"chat-2\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"<think>hm</think>\\n\\nLine one.\\nLine two \\u003cok\\u003e \\u00e9\\u00e9\"}}],\"usage\":{\"total_tokens\":42}}"
const testSigned2 = "{\"event_log\":[{\"body_hash\":\"sha256:db8caffb47ad622c85c460bac1b898edcebba22f3f96d612689385883f25b725\",\"type\":\"request.received\"},{\"body_hash\":\"sha256:aa979c90966f74afd5820a2c9068a4bd631c88d9e1ece4febf126759bfdd0d78\",\"type\":\"response.returned\"}],\"key_id\":\"dstack-kms-receipt-ed25519-v1\"}"
const testSig2 = "0b42936cf47b853af61ff4e7c2524ba05f3751f35e8f6d8dcaa489f7b907bb2be8667d7789832476c76b7357b6880fb96ac719f02e673dbbb061e06f9933b403"
