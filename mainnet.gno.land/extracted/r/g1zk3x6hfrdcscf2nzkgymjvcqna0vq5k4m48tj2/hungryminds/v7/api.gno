package hungryminds

import (
	"chain/runtime"
	"strconv"
	"strings"
)

func i64(n int64) string { return strconv.FormatInt(n, 10) }

func boolJSON(b bool) string {
	if b {
		return "true"
	}
	return "false"
}

func mindJSON(m *Mind, full bool) string {
	var b strings.Builder
	b.WriteString(`{"id":` + i64(m.ID))
	b.WriteString(`,"name":` + jsonString(m.Name))
	b.WriteString(`,"look":{"tone":` + strconv.Itoa(m.Look.Tone) + `,"eyes":` + strconv.Itoa(m.Look.Eyes) + `,"hat":` + strconv.Itoa(m.Look.Hat) + `,"outfit":` + strconv.Itoa(m.Look.Outfit) + `}`)
	b.WriteString(`,"owner":"` + OwnerOf(m.ID).String() + `"`)
	b.WriteString(`,"mood":"` + Mood(m.ID) + `"`)
	b.WriteString(`,"food":` + i64(FoodNow(m.ID)))
	b.WriteString(`,"forSale":` + i64(m.ForSale))
	b.WriteString(`,"delivered":` + i64(m.Delivered))
	b.WriteString(`,"refunded":` + i64(m.Refunded))
	b.WriteString(`,"ratingSum":` + i64(m.RatingSum))
	b.WriteString(`,"ratings":` + i64(m.Ratings))
	b.WriteString(`,"thoughts":` + i64(m.Thoughts))
	b.WriteString(`,"open":` + i64(m.Open))
	b.WriteString(`,"ghost":` + boolJSON(m.Ghost))
	if full {
		b.WriteString(`,"unclaimed":` + i64(m.Unclaimed))
		b.WriteString(`,"asleepSince":` + i64(m.AsleepSince))
		b.WriteString(`,"reapable":` + boolJSON(Reapable(m.ID)))
		b.WriteString(`,"services":[`)
		for i, s := range m.Services {
			if i > 0 {
				b.WriteByte(',')
			}
			b.WriteString(`{"id":` + strconv.Itoa(s.ID) + `,"title":` + jsonString(s.Title) + `,"price":` + i64(s.Price) + `,"live":` + boolJSON(s.Live) + `}`)
		}
		b.WriteString(`]`)
	}
	b.WriteByte('}')
	return b.String()
}

func jobJSON(j *Job) string {
	var b strings.Builder
	b.WriteString(`{"id":` + i64(j.ID))
	b.WriteString(`,"mind":` + i64(j.MindID))
	b.WriteString(`,"service":` + strconv.Itoa(j.ServiceID))
	b.WriteString(`,"buyer":"` + j.Buyer.String() + `"`)
	b.WriteString(`,"owner":"` + j.Owner.String() + `"`)
	b.WriteString(`,"prompt":` + jsonString(j.Prompt))
	b.WriteString(`,"price":` + i64(j.Price))
	b.WriteString(`,"fee":` + i64(j.Fee))
	b.WriteString(`,"deadline":` + i64(j.Deadline))
	b.WriteString(`,"status":"` + j.Status + `"`)
	b.WriteString(`,"reqHash":"` + j.ReqHash + `"`)
	b.WriteString(`,"respHash":"` + j.RespHash + `"`)
	b.WriteString(`,"deliveredAt":` + i64(j.DeliveredAt))
	b.WriteString(`,"stars":` + strconv.Itoa(j.Stars))
	b.WriteByte('}')
	return b.String()
}

func clampLimit(limit int) int {
	if limit <= 0 || limit > 100 {
		return 100
	}
	return limit
}

func ColonyJSON(offset, limit int) string {
	limit = clampLimit(limit)
	var b strings.Builder
	b.WriteByte('[')
	n := 0
	minds.IterateByOffset(offset, limit, func(_ string, v any) bool {
		if n > 0 {
			b.WriteByte(',')
		}
		b.WriteString(mindJSON(v.(*Mind), false))
		n++
		return false
	})
	b.WriteByte(']')
	return b.String()
}

func MindJSON(id int64) string { return mindJSON(mustMind(id), true) }

func JobJSON(id int64) string { return jobJSON(mustJob(id)) }

func jobsFrom(index string, limit int) string {
	limit = clampLimit(limit)
	var b strings.Builder
	b.WriteByte('[')
	n := 0
	jobIndex.ReverseIterate(index+"/", index+"0", func(_ string, v any) bool {
		if n > 0 {
			b.WriteByte(',')
		}
		b.WriteString(jobJSON(mustJob(v.(int64))))
		n++
		return n >= limit
	})
	b.WriteByte(']')
	return b.String()
}

func MindJobsJSON(mindID int64, limit int) string { return jobsFrom("m"+key(mindID), limit) }

func BuyerJobsJSON(buyer address, limit int) string { return jobsFrom("b"+buyer.String(), limit) }

func EconomyJSON() string {
	var b strings.Builder
	b.WriteString(`{"hatchPrice":` + i64(HatchPrice))
	b.WriteString(`,"hatchFood":` + i64(HatchFood))
	b.WriteString(`,"thoughtCost":` + i64(thoughtCost))
	b.WriteString(`,"deliveryFee":` + i64(deliveryFee))
	b.WriteString(`,"foodBar":` + i64(FoodBar))
	b.WriteString(`,"revivePrice":` + i64(RevivePrice))
	b.WriteString(`,"idlePerDay":` + i64(IdlePerDay))
	b.WriteString(`,"ghostAfter":` + i64(ghostAfter))
	b.WriteString(`,"jobBlocks":` + i64(JobBlocks))
	b.WriteString(`,"minPrice":` + i64(thoughtCost*5))
	b.WriteString(`,"minted":` + i64(int64(minds.Size())))
	b.WriteString(`,"supply":` + i64(Supply))
	b.WriteString(`,"treasury":` + i64(treasury))
	b.WriteString(`,"responder":"` + responder.String() + `"`)
	b.WriteString(`,"modelKey":"` + ModelKey() + `"`)
	b.WriteString(`,"model":"` + Model + `"`)
	b.WriteString(`,"height":` + i64(runtime.ChainHeight()))
	b.WriteString(`,"now":` + i64(now()))
	b.WriteByte('}')
	return b.String()
}
