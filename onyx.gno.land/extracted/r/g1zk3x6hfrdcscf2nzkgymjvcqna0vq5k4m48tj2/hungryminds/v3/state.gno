package hungryminds

import (
	"chain/runtime/unsafe"
	"strings"
	"time"

	"gno.land/p/nt/avl/v0"
	"gno.land/p/nt/grc721/v0"
	"gno.land/p/nt/seqid/v0"
	"gno.land/p/nt/ufmt/v0"
)

const (
	HatchPrice         int64 = 1_000_000
	HatchFood          int64 = 100_000
	HatchReserve       int64 = 250_000
	DefaultThoughtCost int64 = 2_000
	MaxThoughtCost     int64 = 100_000
	DefaultDeliveryFee int64 = 40_000
	MaxDeliveryFee     int64 = 1_000_000
	FoodBar            int64 = 47_500
	IdlePerDay         int64 = 10
	RevivePrice        int64 = 100_000
	JobBlocks          int64 = 600
	MaxPrompt                = 1000
	MaxResponse              = 16_000
	MaxServices              = 8
	MaxOpenPerMind           = 20
	MaxOpenPerBuyer          = 5
	MinGhostAfter      int64 = 180
	MaxGhostAfter      int64 = 30 * 86_400
	Supply             int64 = 4_000
	Tones                    = 12
	Variants                 = 11
	Model                    = "qwen/qwen3.8-27b"
)

type Look struct {
	Tone   int
	Eyes   int
	Hat    int
	Outfit int
}

type Service struct {
	ID    int
	Title string
	Price int64
	Live  bool
}

type Mind struct {
	ID          int64
	Name        string
	Look        Look
	Food        int64
	Unclaimed   int64
	ForSale     int64
	Delivered   int64
	Refunded    int64
	RatingSum   int64
	Ratings     int64
	Thoughts    int64
	Open        int64
	LastTick    int64
	AsleepSince int64
	Ghost       bool
	Services    []Service
}

var (
	admin       address
	responder   address
	modelKey    []byte
	treasury    int64
	ghostAfter  int64 = MaxGhostAfter
	thoughtCost int64 = DefaultThoughtCost
	deliveryFee int64 = DefaultDeliveryFee
	nft         *grc721.Token
	ledger      *grc721.PrivateLedger
	minds       avl.Tree
	jobs        avl.Tree
	pay         avl.Tree
	openBy      avl.Tree
	jobIndex    avl.Tree
	mindIDs     seqid.ID
	jobIDs      seqid.ID
)

func init(cur realm) {
	admin = unsafe.OriginCaller()
	nft, ledger = grc721.NewToken("Hungry Minds", "MIND", 0, cur)
}

func now() int64 { return time.Now().Unix() }

func key(id int64) string { return seqid.ID(id).String() }

func tokenID(id int64) grc721.TokenID { return grc721.TokenID(key(id)) }

func mustMind(id int64) *Mind {
	v := minds.Get(key(id))
	if v == nil {
		panic("no such Mind")
	}
	return v.(*Mind)
}

func OwnerOf(id int64) address {
	owner, err := nft.OwnerOf(tokenID(id))
	if err != nil {
		panic(err)
	}
	return owner
}

func idleInterval() int64 { return 86_400 / IdlePerDay }

func burned(m *Mind, at int64) (int64, int64) {
	if m.Ghost || m.AsleepSince != 0 || at <= m.LastTick {
		return 0, m.LastTick
	}
	n := (at - m.LastTick) / idleInterval()
	return n * thoughtCost, m.LastTick + n*idleInterval()
}

func touch(m *Mind) {
	at := now()
	cost, tick := burned(m, at)
	if cost > 0 {
		if cost > m.Food {
			cost = m.Food
		}
		m.Food -= cost
		treasury += cost
		m.LastTick = tick
	}
	if !m.Ghost && m.AsleepSince == 0 && m.Food < thoughtCost {
		m.AsleepSince = at
	}
}

func FoodNow(id int64) int64 {
	m := mustMind(id)
	cost, _ := burned(m, now())
	if cost > m.Food {
		return 0
	}
	return m.Food - cost
}

func Mood(id int64) string {
	m := mustMind(id)
	if m.Ghost {
		return "ghost"
	}
	f := FoodNow(id)
	switch {
	case m.AsleepSince != 0 || f < thoughtCost:
		return "asleep"
	case f*100 >= FoodBar*80:
		return "full"
	case f*100 >= FoodBar*30:
		return "content"
	case f*100 >= FoodBar*10:
		return "hungry"
	}
	return "starving"
}

func Reapable(id int64) bool {
	m := mustMind(id)
	if m.Ghost {
		return false
	}
	asleep := m.AsleepSince
	if asleep == 0 {
		cost, _ := burned(m, now())
		if m.Food-cost >= thoughtCost {
			return false
		}
		asleep = now()
	}
	return now()-asleep >= ghostAfter
}

func Rating(id int64) string {
	m := mustMind(id)
	if m.Ratings == 0 {
		return "no ratings"
	}
	tenths := m.RatingSum * 10 / m.Ratings
	return ufmt.Sprintf("%d.%d", tenths/10, tenths%10)
}

func GetMind(id int64) Mind { return *mustMind(id) }

func Treasury() int64 { return treasury }

func GhostAfter() int64 { return ghostAfter }

func Responder() address { return responder }

func Minted() int64 { return int64(minds.Size()) }

func cleanName(name string) string {
	name = strings.TrimSpace(name)
	if len(name) == 0 || len(name) > 24 {
		panic("a name is 1 to 24 characters")
	}
	for _, r := range name {
		if r < 0x20 || r == '|' || r == '<' || r == '>' || r == '[' || r == ']' || r == '`' || r == '\\' {
			panic("a name may not contain control characters or | < > [ ] ` \\")
		}
	}
	return name
}

func checkLook(l Look) {
	if l.Tone < 0 || l.Tone >= Tones || l.Eyes < 0 || l.Eyes >= Variants || l.Hat < 0 || l.Hat >= Variants || l.Outfit < 0 || l.Outfit >= Variants {
		panic("look out of range")
	}
}

func ThoughtCost() int64 { return thoughtCost }

func DeliveryFee() int64 { return deliveryFee }
