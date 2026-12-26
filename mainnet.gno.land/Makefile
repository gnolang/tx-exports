REMOTE = "https://rpc.gno.land"
SHORTNAME = mainnet

# the chain fetch requires the RPC to serve; see check-chain-id in ../rules.mk
CHAIN_ID = gnoland-1

# the gno release this chain's nodes run; see GNO_REF in ../rules.mk
GNO_REF = v1.10.0

# No USE_WS: unlike the *.testnets.gno.land endpoints, rpc.gno.land does not
# WAF-block high-volume HTTP batch fetches, and HTTP is the faster transport
# (tx results are batched over HTTP but not over WS).

# at an average of ~3.8 secs per block, mainnet produces ~22_800 blocks per day
# 100k allows us to catch up if the exporter falls behind
MAX_INTERVAL = 100000

# ':=' so each height is read exactly once per make run: every reference
# (--to-block, output filename, metadata update) must see the same value,
# otherwise consecutive runs drift and leave gaps or overlaps in the export.
FROM_BLOCK := $(shell cat metadata.json | jq -r '.latest_block_height + 1')
LATEST_BLOCK_HEIGHT := $(shell curl -s $(REMOTE)/status | jq -r '.result.sync_info.latest_block_height')
TO_BLOCK = $(LATEST_BLOCK_HEIGHT)

ifeq ($(shell echo "$(TO_BLOCK) - $(FROM_BLOCK) >= $(MAX_INTERVAL)" | bc ), 1)
	TO_BLOCK = $(shell echo "$(FROM_BLOCK) + $(MAX_INTERVAL) - 1" | bc)
endif

-include ../rules.mk
