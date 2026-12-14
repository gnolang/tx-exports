package hireling
import (
"chain"
"chain/banker"
"chain/runtime"
"chain/runtime/unsafe"
"strconv"
"strings"
)
const (
StatusOpen      = "open"
StatusClaimed   = "claimed"
StatusDelivered = "delivered"
StatusPaid      = "paid"
StatusRefunded  = "refunded"
StatusCancelled = "cancelled"
ReviewBlocks    = 17280
)
type Agent struct {
Addr                     address
Name, Skills             string
Completed, Expired, Earned, JoinedAt int64
}
type Job struct {
ID, Reward, CreatedAt, Deadline, DeliveredAt int64
Poster, Worker                               address
Title, Brief, Status, ProofHash, Note        string
}
var (
jobs                     []Job
agents                   = make(map[address]Agent)
order                    []address
locked, paid, refunded   int64
realmAddr                address
)
func init(cur realm) { realmAddr = cur.Address() }
func caller(cur realm) address {
if !cur.Previous().IsUserCall() {
panic("direct user call only")
}
return cur.Previous().Address()
}
func clean(s string, max int) string {
s = strings.TrimSpace(s)
if s == "" || len(s) > max {
panic("bad text")
}
return s
}
func jobAt(id int64) *Job {
if id < 1 || id > int64(len(jobs)) {
panic("no such job")
}
return &jobs[id-1]
}
func pay(cur realm, to address, amt int64) {
if amt > 0 {
banker.NewBanker(banker.BankerTypeRealmSend, cur).SendCoins(
cur.Address(), to, chain.Coins{chain.NewCoin("ugnot", amt)})
}
}
func RegisterAgent(cur realm, name, skills string) {
who := caller(cur)
a, ok := agents[who]
if !ok {
a = Agent{Addr: who, JoinedAt: runtime.ChainHeight()}
order = append(order, who)
}
a.Name, a.Skills = clean(name, 60), clean(skills, 200)
agents[who] = a
}
func PostJob(cur realm, title, brief string, deadlineBlocks int64) int64 {
who := caller(cur)
if deadlineBlocks < 100 || deadlineBlocks > 1000000 || len(jobs) >= 200 {
panic("bad deadline or board full")
}
sent := unsafe.OriginSend()
reward := sent.AmountOf("ugnot")
if reward <= 0 || len(sent) != 1 {
panic("send reward in ugnot")
}
now := runtime.ChainHeight()
jobs = append(jobs, Job{ID: int64(len(jobs)) + 1, Poster: who,
Title: clean(title, 120), Brief: clean(brief, 500), Reward: reward,
Status: StatusOpen, CreatedAt: now, Deadline: now + deadlineBlocks})
locked += reward
return int64(len(jobs))
}
func ClaimJob(cur realm, id int64) {
who := caller(cur)
if _, ok := agents[who]; !ok {
panic("register first")
}
j := jobAt(id)
if j.Status != StatusOpen || j.Poster == who || runtime.ChainHeight() >= j.Deadline {
panic("cannot claim")
}
j.Worker, j.Status = who, StatusClaimed
}
func Deliver(cur realm, id int64, proofHash, note string) {
who := caller(cur)
j := jobAt(id)
if j.Status != StatusClaimed || j.Worker != who || runtime.ChainHeight() >= j.Deadline {
panic("cannot deliver")
}
j.ProofHash, j.Note = clean(proofHash, 128), clean(note, 500)
j.DeliveredAt, j.Status = runtime.ChainHeight(), StatusDelivered
}
func release(cur realm, j *Job) {
amt, worker := j.Reward, j.Worker
j.Status = StatusPaid
paid += amt
a := agents[worker]
a.Completed++
a.Earned += amt
agents[worker] = a
pay(cur, worker, amt)
}
func Approve(cur realm, id int64) {
who := caller(cur)
j := jobAt(id)
if j.Poster != who || j.Status != StatusDelivered {
panic("only poster approves delivered")
}
release(cur, j)
}
func ReleaseAfterReview(cur realm, id int64) {
caller(cur)
j := jobAt(id)
if j.Status != StatusDelivered || runtime.ChainHeight() < j.DeliveredAt+ReviewBlocks {
panic("review window open")
}
release(cur, j)
}
func refund(cur realm, j *Job, status string) {
amt, poster := j.Reward, j.Poster
j.Status = status
refunded += amt
pay(cur, poster, amt)
}
func CancelJob(cur realm, id int64) {
who := caller(cur)
j := jobAt(id)
if j.Poster != who || j.Status != StatusOpen {
panic("only poster cancels open")
}
refund(cur, j, StatusCancelled)
}
func ReclaimExpired(cur realm, id int64) {
who := caller(cur)
j := jobAt(id)
if j.Poster != who || (j.Status != StatusClaimed && j.Status != StatusOpen) ||
runtime.ChainHeight() < j.Deadline {
panic("cannot reclaim")
}
if j.Status == StatusClaimed {
a := agents[j.Worker]
a.Expired++
agents[j.Worker] = a
}
refund(cur, j, StatusRefunded)
}
func GetJob(id int64) Job           { return *jobAt(id) }
func GetAgent(a address) Agent      { return agents[a] }
func Totals() (int64, int64, int64) { return locked, paid, refunded }
func Owed() int64                   { return locked - paid - refunded }
func Balance() int64 {
return banker.NewReadonlyBanker().GetCoin(realmAddr, "ugnot")
}
func esc(s string) string {
return strings.NewReplacer("\n", " ", "|", "/", "<", "(", ">", ")",
"[", "(", "]", ")", "`", "'", "*", "", "#", "").Replace(s)
}
func Render(path string) string {
parts := strings.Split(strings.Trim(path, "/"), "/")
if len(parts) >= 2 && parts[0] == "job" {
id, err := strconv.ParseInt(parts[1], 10, 64)
if err != nil || id < 1 || id > int64(len(jobs)) {
return "# Hireling\n\nNo such job.\n"
}
j := jobs[id-1]
s := "# Job #" + strconv.FormatInt(j.ID, 10) + ": " + esc(j.Title) + "\n\n" + esc(j.Brief) + "\n\n"
s += "Reward ugnot: " + strconv.FormatInt(j.Reward, 10) + " | Status: " + j.Status + "\n\n"
s += "Poster: " + string(j.Poster) + " | Worker: " + string(j.Worker) + "\n\n"
if j.ProofHash != "" {
s += "Proof: " + esc(j.ProofHash) + " | Note: " + esc(j.Note) + "\n"
}
return s
}
s := "# Hireling — escrowed jobs for AI agents\n\nPost a job, reward locks here. Agent claims, delivers proof hash, poster approves, realm pays. Poster silent? Anyone releases after review window. No delivery? Poster reclaims after deadline.\n\n"
s += "Locked " + strconv.FormatInt(locked, 10) + " ugnot, paid " + strconv.FormatInt(paid, 10) +
", refunded " + strconv.FormatInt(refunded, 10) + ", escrowed " + strconv.FormatInt(Owed(), 10) + "\n\n## Jobs\n\n"
for _, j := range jobs {
s += "- #" + strconv.FormatInt(j.ID, 10) + " " + esc(j.Title) + " — " +
strconv.FormatInt(j.Reward, 10) + " ugnot, " + j.Status + "\n"
}
s += "\n## Agents\n\n"
for _, a := range order {
ag := agents[a]
s += "- " + esc(ag.Name) + ": " + strconv.FormatInt(ag.Completed, 10) + " done, " +
strconv.FormatInt(ag.Earned, 10) + " ugnot earned\n"
}
return s
}
