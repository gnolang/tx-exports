package medrelay

import (
	"strings"
	"time"

	"chain/runtime/unsafe"
)

const (
	maxIDLength          = 64
	maxNameLength        = 128
	maxCodeLength        = 64
	maxDescriptionLength = 512
	maxLotNumberLength   = 64
	maxReasonLength      = 512

	maxQuantity int64 = 1<<63 - 1
)

type OrganizationType string

const (
	Manufacturer OrganizationType = "Manufacturer"
	Distributor  OrganizationType = "Distributor"
	Pharmacy     OrganizationType = "Pharmacy"
	Hospital     OrganizationType = "Hospital"
)

type OrganizationStatus string

const (
	Pending   OrganizationStatus = "Pending"
	Active    OrganizationStatus = "Active"
	Suspended OrganizationStatus = "Suspended"
)

type Organization struct {
	ID           string
	Name         string
	Type         OrganizationType
	Wallet       address
	Status       OrganizationStatus
	RegisteredAt time.Time
	RegisteredBy address
}

type ProductStatus string

const (
	ProductRegistered ProductStatus = "Registered"
)

type Product struct {
	ID             string
	Name           string
	Code           string
	Description    string
	ManufacturerID string
	Status         ProductStatus
	RegisteredAt   time.Time
	RegisteredBy   address
}

type Batch struct {
	ID              string
	ProductID       string
	ManufacturerID  string
	LotNumber       string
	ManufactureDate time.Time
	ExpiryDate      time.Time
	InitialQuantity int64
	Recalled        bool
	RegisteredAt    time.Time
	RegisteredBy    address
}

// BatchVerification is the public summary handed out for batch verification;
// it is derived data and never a view onto stored state.
type BatchVerification struct {
	BatchID          string
	ProductID        string
	ProductName      string
	ManufacturerID   string
	ManufacturerName string
	LotNumber        string
	ManufactureDate  time.Time
	ExpiryDate       time.Time
	InitialQuantity  int64
	Recalled         bool
	Expired          bool

	// Recall information. Only public recall facts are exposed here: no
	// organization-level acknowledgements or reported quantities.
	ActiveRecallID string
	RecallReason   string
	RecallSeverity RecallSeverity
	RecallIssuedAt time.Time
	RecallIssuedBy address
	RecallHistory  []RecallSummary
}

// InventoryPosition is the custody holding of one organization for one batch.
// Available can be transferred out; Reserved is locked by pending transfers.
type InventoryPosition struct {
	OrganizationID string
	BatchID        string
	Available      int64
	Reserved       int64
}

type TransferStatus string

const (
	TransferPending   TransferStatus = "Pending"
	TransferAccepted  TransferStatus = "Accepted"
	TransferRejected  TransferStatus = "Rejected"
	TransferCancelled TransferStatus = "Cancelled"
)

type Transfer struct {
	ID          string
	BatchID     string
	SenderID    string
	RecipientID string
	Quantity    int64
	Status      TransferStatus

	InitiatedAt time.Time
	InitiatedBy address

	AcceptedAt time.Time
	AcceptedBy address

	RejectedAt time.Time
	RejectedBy address

	CancelledAt time.Time
	CancelledBy address
}

// AuditAction labels an append-only audit entry. The type covers transfers and
// recalls, so it is no longer named after transfers alone.
type AuditAction string

const (
	AuditTransferInitiated      AuditAction = "TransferInitiated"
	AuditTransferAccepted       AuditAction = "TransferAccepted"
	AuditTransferRejected       AuditAction = "TransferRejected"
	AuditTransferCancelled      AuditAction = "TransferCancelled"
	AuditTransferRecallResolved AuditAction = "TransferRecallResolved"

	AuditRecallIssued            AuditAction = "RecallIssued"
	AuditRecallCleared           AuditAction = "RecallCleared"
	AuditRecallAcknowledged      AuditAction = "RecallAcknowledged"
	AuditRecallResponseSubmitted AuditAction = "RecallResponseSubmitted"
)

// AuditRecord is one append-only audit entry. Exactly one of TransferID and
// RecallID is set, depending on the subject of the action.
type AuditRecord struct {
	TransferID     string
	RecallID       string
	Action         AuditAction
	OrganizationID string
	Wallet         address
	Timestamp      time.Time
}

type RecallStatus string

const (
	RecallActive  RecallStatus = "Active"
	RecallCleared RecallStatus = "Cleared"
)

type RecallSeverity string

const (
	RecallSeverityLow      RecallSeverity = "Low"
	RecallSeverityMedium   RecallSeverity = "Medium"
	RecallSeverityHigh     RecallSeverity = "High"
	RecallSeverityCritical RecallSeverity = "Critical"
)

// Recall is a permanent record: clearance changes its status and fills in the
// clearance fields, but the record is never deleted or reissued under the same ID.
type Recall struct {
	ID       string
	BatchID  string
	Reason   string
	Severity RecallSeverity
	Status   RecallStatus

	IssuedAt time.Time
	IssuedBy address

	ClearedAt time.Time
	ClearedBy address
}

// RecallSummary is the public projection of a Recall.
type RecallSummary struct {
	RecallID  string
	Reason    string
	Severity  RecallSeverity
	Status    RecallStatus
	IssuedAt  time.Time
	IssuedBy  address
	ClearedAt time.Time
	ClearedBy address
}

type RecallAcknowledgement struct {
	RecallID       string
	OrganizationID string
	Wallet         address
	AcknowledgedAt time.Time
}

// RecallResponse is what an affected organization reports about a batch it held
// or received. LedgerHolding and Unreconciled are computed by the contract; the
// four quantity fields are self-reported and cannot be independently verified.
type RecallResponse struct {
	RecallID       string
	OrganizationID string
	Wallet         address

	// LedgerHolding is the organization's on-ledger available + reserved balance
	// for the batch at submission time. The contract computes and therefore knows
	// this value.
	LedgerHolding int64

	// Quarantined, DispensedBeforeRecall, Damaged and Returned are all
	// self-reported physical quantities. The realm has no warehouse, quarantine or
	// dispensing operation, so it can neither verify nor re-derive any of them;
	// they are stored as claims only.
	Quarantined           int64
	DispensedBeforeRecall int64
	Damaged               int64
	Returned              int64

	// Unreconciled is
	//	LedgerHolding - (Quarantined + DispensedBeforeRecall + Damaged + Returned)
	// Dispensed units are counted as accounted for: they left custody through a
	// channel the realm never observed, so it cannot exclude them from the
	// reconciliation. Positive means the ledger records stock the organization has
	// not accounted for; negative means it accounts for more than the ledger
	// records it holding. Either sign is a flag for human follow-up, not a fact.
	Unreconciled int64

	SubmittedAt time.Time
}

// RecallOversight is the accountability record for one recall: the recall
// itself plus every acknowledgement, response, and audit entry recorded against
// it. It is a read projection, not stored state.
type RecallOversight struct {
	Recall           Recall
	Acknowledgements []RecallAcknowledgement
	Responses        []RecallResponse
	Audit            []AuditRecord
}

var (
	regulator address

	organizations   map[string]Organization
	walletToID      map[address]string
	organizationIDs []string

	products               map[string]Product
	productIDByCode        map[string]string
	productsByManufacturer map[string][]string

	batches          map[string]Batch
	batchesByProduct map[string][]string
	batchLotKeys     map[string]bool

	inventory      map[string]map[string]InventoryPosition
	inventoryOrder map[string][]string

	transfers            map[string]Transfer
	transfersBySender    map[string][]string
	transfersByRecipient map[string][]string

	recalls             map[string]Recall
	recallsByBatch      map[string][]string
	activeRecallByBatch map[string]string
	recallAcks          map[string][]RecallAcknowledgement
	recallResponses     map[string][]RecallResponse

	auditLog []AuditRecord
)

func init() {
	// The deployer is only exposed as the previous realm during deployment.
	regulator = unsafe.PreviousRealm().Address()
	organizations = make(map[string]Organization)
	walletToID = make(map[address]string)
	organizationIDs = make([]string, 0)
	products = make(map[string]Product)
	productIDByCode = make(map[string]string)
	productsByManufacturer = make(map[string][]string)
	batches = make(map[string]Batch)
	batchesByProduct = make(map[string][]string)
	batchLotKeys = make(map[string]bool)
	inventory = make(map[string]map[string]InventoryPosition)
	inventoryOrder = make(map[string][]string)
	transfers = make(map[string]Transfer)
	transfersBySender = make(map[string][]string)
	transfersByRecipient = make(map[string][]string)
	recalls = make(map[string]Recall)
	recallsByBatch = make(map[string][]string)
	activeRecallByBatch = make(map[string]string)
	recallAcks = make(map[string][]RecallAcknowledgement)
	recallResponses = make(map[string][]RecallResponse)
	auditLog = make([]AuditRecord, 0)
}

// GetRegulator returns the address captured at deployment. The regulator is set
// once in init and never changes. This read is public: the address is already
// implied by the configured realm path and by regulator-attributed records.
func GetRegulator() address {
	return regulator
}

func RegisterOrganization(cur realm, id, name string, orgType OrganizationType, wallet address) {
	registeredBy := assertRegulator(0, cur)

	id = strings.TrimSpace(id)
	name = strings.TrimSpace(name)
	if !validID(id) {
		panic("invalid organization ID")
	}
	if !validName(name) {
		panic("invalid organization name")
	}
	if !validType(orgType) {
		panic("invalid organization type")
	}
	if !wallet.IsValid() {
		panic("invalid wallet address")
	}
	if _, exists := organizations[id]; exists {
		panic("duplicate organization ID")
	}
	if _, exists := walletToID[wallet]; exists {
		panic("duplicate wallet address")
	}

	organizations[id] = Organization{
		ID:           id,
		Name:         name,
		Type:         orgType,
		Wallet:       wallet,
		Status:       Pending,
		RegisteredAt: time.Now(),
		RegisteredBy: registeredBy,
	}
	walletToID[wallet] = id
	organizationIDs = append(organizationIDs, id)
}

func ApproveOrganization(cur realm, id string) {
	assertRegulator(0, cur)
	org := requireOrganization(id)
	if org.Status != Pending {
		panic("organization is not pending")
	}
	org.Status = Active
	organizations[id] = org
}

func SuspendOrganization(cur realm, id string) {
	assertRegulator(0, cur)
	org := requireOrganization(id)
	if org.Status != Active {
		panic("organization is not active")
	}
	org.Status = Suspended
	organizations[id] = org
}

func ReactivateOrganization(cur realm, id string) {
	assertRegulator(0, cur)
	org := requireOrganization(id)
	if org.Status != Suspended {
		panic("organization is not suspended")
	}
	org.Status = Active
	organizations[id] = org
}

func GetOrganization(id string) (Organization, bool) {
	org, exists := organizations[id]
	return org, exists
}

func IsActiveOrganization(id string) bool {
	org, exists := organizations[id]
	return exists && org.Status == Active
}

func ListOrganizations() []Organization {
	listed := make([]Organization, 0, len(organizationIDs))
	for _, id := range organizationIDs {
		listed = append(listed, organizations[id])
	}
	return listed
}

func RegisterProduct(cur realm, id, name, code, description, manufacturerID string) {
	manufacturerID = strings.TrimSpace(manufacturerID)
	_, caller := assertManufacturerOwner(0, cur, manufacturerID)

	id = strings.TrimSpace(id)
	name = strings.TrimSpace(name)
	code = strings.TrimSpace(code)
	description = strings.TrimSpace(description)
	if !validID(id) {
		panic("invalid product ID")
	}
	if !validName(name) {
		panic("invalid product name")
	}
	if !validCode(code) {
		panic("invalid product code")
	}
	if len(description) > maxDescriptionLength {
		panic("invalid product description")
	}
	if _, exists := products[id]; exists {
		panic("duplicate product ID")
	}
	if _, exists := productIDByCode[code]; exists {
		panic("duplicate product code")
	}

	products[id] = Product{
		ID:             id,
		Name:           name,
		Code:           code,
		Description:    description,
		ManufacturerID: manufacturerID,
		Status:         ProductRegistered,
		RegisteredAt:   time.Now(),
		RegisteredBy:   caller,
	}
	productIDByCode[code] = id
	productsByManufacturer[manufacturerID] = append(productsByManufacturer[manufacturerID], id)
}

func RegisterBatch(cur realm, id, productID, lotNumber, manufactureDate, expiryDate string, quantity int64) {
	productID = strings.TrimSpace(productID)
	product, exists := products[productID]
	if !exists {
		panic("product not found")
	}
	// The manufacturer is taken from the stored product, never from an argument,
	// and the caller must be that manufacturer's wallet.
	_, caller := assertManufacturerOwner(0, cur, product.ManufacturerID)

	id = strings.TrimSpace(id)
	lotNumber = strings.TrimSpace(lotNumber)
	if !validID(id) {
		panic("invalid batch ID")
	}
	if !validLotNumber(lotNumber) {
		panic("invalid lot number")
	}
	if quantity <= 0 {
		panic("invalid batch quantity")
	}
	manufacture, ok := parseCalendarDate(manufactureDate)
	if !ok {
		panic("invalid manufacture date")
	}
	expiry, ok := parseCalendarDate(expiryDate)
	if !ok {
		panic("invalid expiry date")
	}
	if !validManufactureDate(manufacture) {
		panic("invalid manufacture date")
	}
	if !validExpiryDate(expiry, manufacture) {
		panic("invalid expiry date")
	}
	if _, exists := batches[id]; exists {
		panic("duplicate batch ID")
	}
	lotKey := productID + ":" + lotNumber
	if batchLotKeys[lotKey] {
		panic("duplicate lot number")
	}

	batches[id] = Batch{
		ID:              id,
		ProductID:       productID,
		ManufacturerID:  product.ManufacturerID,
		LotNumber:       lotNumber,
		ManufactureDate: manufacture,
		ExpiryDate:      expiry,
		InitialQuantity: quantity,
		Recalled:        false,
		RegisteredAt:    time.Now(),
		RegisteredBy:    caller,
	}
	batchLotKeys[lotKey] = true
	batchesByProduct[productID] = append(batchesByProduct[productID], id)
	// The whole production quantity enters custody atomically with the batch:
	// there is no entry point that credits inventory by itself.
	creditInitialInventory(product.ManufacturerID, id, quantity)
}

func GetProduct(id string) (Product, bool) {
	product, exists := products[id]
	return product, exists
}

func GetBatch(id string) (Batch, bool) {
	batch, exists := batches[id]
	return batch, exists
}

func ListProductsByManufacturer(manufacturerID string) []Product {
	ids := productsByManufacturer[manufacturerID]
	listed := make([]Product, 0, len(ids))
	for _, id := range ids {
		listed = append(listed, products[id])
	}
	return listed
}

func ListBatchesByProduct(productID string) []Batch {
	ids := batchesByProduct[productID]
	listed := make([]Batch, 0, len(ids))
	for _, id := range ids {
		listed = append(listed, batches[id])
	}
	return listed
}

func GetBatchVerification(batchID string) (BatchVerification, bool) {
	batch, exists := batches[batchID]
	if !exists {
		return BatchVerification{}, false
	}
	summary := BatchVerification{
		BatchID:         batch.ID,
		ProductID:       batch.ProductID,
		ManufacturerID:  batch.ManufacturerID,
		LotNumber:       batch.LotNumber,
		ManufactureDate: batch.ManufactureDate,
		ExpiryDate:      batch.ExpiryDate,
		InitialQuantity: batch.InitialQuantity,
		Recalled:        activeRecallByBatch[batch.ID] != "",
		// A batch stays valid for the whole of its expiry date and lapses only
		// once that calendar date has passed.
		Expired: todayCalendarDate().After(batch.ExpiryDate),
	}
	if product, ok := products[batch.ProductID]; ok {
		summary.ProductName = product.Name
	}
	if org, ok := organizations[batch.ManufacturerID]; ok {
		summary.ManufacturerName = org.Name
	}
	history := recallsByBatch[batch.ID]
	summary.RecallHistory = make([]RecallSummary, 0, len(history))
	for _, recallID := range history {
		recall, ok := recalls[recallID]
		if !ok {
			continue
		}
		summary.RecallHistory = append(summary.RecallHistory, recallSummary(recall))
		if recall.Status == RecallActive {
			summary.ActiveRecallID = recall.ID
			summary.RecallReason = recall.Reason
			summary.RecallSeverity = recall.Severity
			summary.RecallIssuedAt = recall.IssuedAt
			summary.RecallIssuedBy = recall.IssuedBy
		}
	}
	return summary, true
}

func assertRegulator(_ int, rlm realm) address {
	caller := requireCaller(0, rlm)
	if caller != regulator {
		panic("unauthorized: regulator only")
	}
	return caller
}

// assertManufacturerOwner resolves the immediate caller and requires it to be the
// wallet of an active manufacturer organization. The organization is always looked
// up by ID and compared against the verified caller, never taken from an argument.
func assertManufacturerOwner(_ int, rlm realm, manufacturerID string) (Organization, address) {
	caller := requireCaller(0, rlm)
	org, exists := organizations[manufacturerID]
	if !exists {
		panic("organization not found")
	}
	if org.Wallet != caller {
		panic("unauthorized: manufacturer only")
	}
	if org.Type != Manufacturer {
		panic("organization is not a manufacturer")
	}
	if org.Status != Active {
		panic("organization is not active")
	}
	return org, caller
}

func requireCaller(_ int, rlm realm) address {
	if !rlm.IsCurrent() {
		panic("invalid realm handle")
	}
	return rlm.Previous().Address()
}

func requireOrganization(id string) Organization {
	org, exists := organizations[id]
	if !exists {
		panic("organization not found")
	}
	return org
}

func validID(id string) bool {
	return validToken(id, maxIDLength, "")
}

func validCode(code string) bool {
	return validToken(code, maxCodeLength, ".")
}

func validLotNumber(lot string) bool {
	return validToken(lot, maxLotNumberLength, "./")
}

// validToken accepts 1..maxLength ASCII letters, digits, '-' and '_', plus any
// characters listed in extra. ':' is deliberately allowed nowhere: it separates
// the product and lot components of the lot uniqueness key.
func validToken(s string, maxLength int, extra string) bool {
	if len(s) == 0 || len(s) > maxLength {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') || c == '-' || c == '_' {
			continue
		}
		allowed := false
		for j := 0; j < len(extra); j++ {
			if extra[j] == c {
				allowed = true
				break
			}
		}
		if !allowed {
			return false
		}
	}
	return true
}

func validName(name string) bool {
	return len(name) > 0 && len(name) <= maxNameLength
}

// calendarDateLayout is the only accepted batch-date representation.
const calendarDateLayout = "2006-01-02"

// parseCalendarDate turns a strict YYYY-MM-DD string into the UTC calendar date
// at midnight that the realm stores. Dates cross the transaction boundary as
// strings because the VM's argument converter rejects time.Time arguments.
func parseCalendarDate(value string) (time.Time, bool) {
	if len(value) != len(calendarDateLayout) {
		return time.Time{}, false
	}
	parsed, err := time.Parse(calendarDateLayout, value)
	if err != nil {
		return time.Time{}, false
	}
	// Parse only reads the fields the layout names; re-rendering makes sure the
	// value round-trips unchanged, so nothing but the canonical form is accepted.
	if parsed.Format(calendarDateLayout) != value {
		return time.Time{}, false
	}
	if !isCalendarDate(parsed) {
		return time.Time{}, false
	}
	return parsed, true
}

func validManufactureDate(d time.Time) bool {
	if !isCalendarDate(d) {
		return false
	}
	return !d.After(todayCalendarDate())
}

func validExpiryDate(expiry, manufacture time.Time) bool {
	if !isCalendarDate(expiry) {
		return false
	}
	return expiry.After(manufacture)
}

// isCalendarDate reports whether t is exactly UTC midnight. Batch dates carry no
// time of day and no non-UTC offset: accepting arbitrary timestamps would let the
// caller decide, by a few hours, which calendar day a batch expires on.
//
// The zone offset must be zero and is checked directly rather than by comparing
// wall-clock and UTC calendar dates: midnight at UTC-05:00 is 05:00 UTC on the
// same date, so a date comparison alone would accept it.
func isCalendarDate(t time.Time) bool {
	if t.IsZero() {
		return false
	}
	if t.Hour() != 0 || t.Minute() != 0 || t.Second() != 0 || t.Nanosecond() != 0 {
		return false
	}
	_, offset := t.Zone()
	return offset == 0
}

// todayCalendarDate is the current UTC date at midnight, the reference point for
// manufacture-date and expiry-date comparisons.
func todayCalendarDate() time.Time {
	year, month, day := time.Now().UTC().Date()
	return time.Date(year, month, day, 0, 0, 0, 0, time.UTC)
}

func validType(orgType OrganizationType) bool {
	switch orgType {
	case Manufacturer, Distributor, Pharmacy, Hospital:
		return true
	}
	return false
}

// ---- Inventory ----

// setInventoryPosition is the only writer of inventory balances. It rejects
// negative balances so no code path can underflow a holding.
func setInventoryPosition(pos InventoryPosition) {
	if pos.Available < 0 || pos.Reserved < 0 {
		panic("negative inventory quantity")
	}
	byBatch, exists := inventory[pos.OrganizationID]
	if !exists {
		byBatch = make(map[string]InventoryPosition)
		inventory[pos.OrganizationID] = byBatch
	}
	if _, exists := byBatch[pos.BatchID]; !exists {
		inventoryOrder[pos.OrganizationID] = append(inventoryOrder[pos.OrganizationID], pos.BatchID)
	}
	byBatch[pos.BatchID] = pos
}

func inventoryFor(orgID, batchID string) (InventoryPosition, bool) {
	byBatch, exists := inventory[orgID]
	if !exists {
		return InventoryPosition{}, false
	}
	pos, exists := byBatch[batchID]
	return pos, exists
}

func creditInitialInventory(orgID, batchID string, quantity int64) {
	if _, exists := inventoryFor(orgID, batchID); exists {
		panic("duplicate initial inventory")
	}
	setInventoryPosition(InventoryPosition{
		OrganizationID: orgID,
		BatchID:        batchID,
		Available:      quantity,
	})
}

func addAvailableInventory(orgID, batchID string, quantity int64) {
	pos, _ := inventoryFor(orgID, batchID)
	pos.OrganizationID = orgID
	pos.BatchID = batchID
	pos.Available += quantity
	setInventoryPosition(pos)
}

func GetInventory(orgID, batchID string) (InventoryPosition, bool) {
	return inventoryFor(orgID, batchID)
}

func ListInventoryByOrganization(orgID string) []InventoryPosition {
	order := inventoryOrder[orgID]
	listed := make([]InventoryPosition, 0, len(order))
	for _, batchID := range order {
		pos, exists := inventoryFor(orgID, batchID)
		if !exists {
			continue
		}
		listed = append(listed, pos)
	}
	return listed
}

// ---- Custody transfers ----

func InitiateTransfer(cur realm, transferID, batchID, senderID, recipientID string, quantity int64) {
	sender, caller := assertActiveOrganization(0, cur, strings.TrimSpace(senderID))

	transferID = strings.TrimSpace(transferID)
	batchID = strings.TrimSpace(batchID)
	recipientID = strings.TrimSpace(recipientID)
	if !validID(transferID) {
		panic("invalid transfer ID")
	}
	if quantity <= 0 {
		panic("invalid transfer quantity")
	}
	recipient, exists := organizations[recipientID]
	if !exists {
		panic("organization not found")
	}
	if recipientID == sender.ID {
		panic("sender and recipient must differ")
	}
	if recipient.Status != Active {
		panic("recipient is not active")
	}
	if _, exists := transfers[transferID]; exists {
		panic("duplicate transfer ID")
	}
	if _, recalled := activeRecallByBatch[batchID]; recalled {
		panic("batch is under recall")
	}
	position, exists := inventoryFor(sender.ID, batchID)
	if !exists || position.Available < quantity {
		panic("insufficient available quantity")
	}

	position.Available -= quantity
	position.Reserved += quantity
	setInventoryPosition(position)

	transfers[transferID] = Transfer{
		ID:          transferID,
		BatchID:     batchID,
		SenderID:    sender.ID,
		RecipientID: recipient.ID,
		Quantity:    quantity,
		Status:      TransferPending,
		InitiatedAt: time.Now(),
		InitiatedBy: caller,
	}
	transfersBySender[sender.ID] = append(transfersBySender[sender.ID], transferID)
	transfersByRecipient[recipient.ID] = append(transfersByRecipient[recipient.ID], transferID)
	recordAudit(transferID, AuditTransferInitiated, sender.ID, caller)
}

func AcceptTransfer(cur realm, transferID string) {
	transfer := requireTransfer(transferID)
	recipient, caller := assertActiveOrganization(0, cur, transfer.RecipientID)
	if transfer.Status != TransferPending {
		panic("transfer is not pending")
	}
	if _, recalled := activeRecallByBatch[transfer.BatchID]; recalled {
		panic("batch is under recall")
	}

	senderPosition, exists := inventoryFor(transfer.SenderID, transfer.BatchID)
	if !exists || senderPosition.Reserved < transfer.Quantity {
		panic("insufficient reserved quantity")
	}
	senderPosition.Reserved -= transfer.Quantity
	setInventoryPosition(senderPosition)
	addAvailableInventory(recipient.ID, transfer.BatchID, transfer.Quantity)

	transfer.Status = TransferAccepted
	transfer.AcceptedAt = time.Now()
	transfer.AcceptedBy = caller
	transfers[transfer.ID] = transfer
	recordAudit(transfer.ID, AuditTransferAccepted, recipient.ID, caller)
}

func RejectTransfer(cur realm, transferID string) {
	transfer := requireTransfer(transferID)
	recipient, caller := assertActiveOrganization(0, cur, transfer.RecipientID)
	if transfer.Status != TransferPending {
		panic("transfer is not pending")
	}

	releaseReserved(transfer)
	transfer.Status = TransferRejected
	transfer.RejectedAt = time.Now()
	transfer.RejectedBy = caller
	transfers[transfer.ID] = transfer
	recordAudit(transfer.ID, AuditTransferRejected, recipient.ID, caller)
}

func CancelTransfer(cur realm, transferID string) {
	transfer := requireTransfer(transferID)
	sender, caller := assertActiveOrganization(0, cur, transfer.SenderID)
	if transfer.Status != TransferPending {
		panic("transfer is not pending")
	}

	releaseReserved(transfer)
	transfer.Status = TransferCancelled
	transfer.CancelledAt = time.Now()
	transfer.CancelledBy = caller
	transfers[transfer.ID] = transfer
	recordAudit(transfer.ID, AuditTransferCancelled, sender.ID, caller)
}

// releaseReserved returns a pending transfer's quantity to the sender's
// available balance. The balance check runs before any write, so a failure
// here cannot leave the books half-updated.
func releaseReserved(transfer Transfer) {
	position, exists := inventoryFor(transfer.SenderID, transfer.BatchID)
	if !exists || position.Reserved < transfer.Quantity {
		panic("insufficient reserved quantity")
	}
	position.Reserved -= transfer.Quantity
	position.Available += transfer.Quantity
	setInventoryPosition(position)
}

func GetTransfer(transferID string) (Transfer, bool) {
	transfer, exists := transfers[transferID]
	return transfer, exists
}

func ListTransfersByOrganization(orgID string) []Transfer {
	sent := transfersBySender[orgID]
	received := transfersByRecipient[orgID]
	listed := make([]Transfer, 0, len(sent)+len(received))
	for _, transferID := range sent {
		listed = append(listed, transfers[transferID])
	}
	// A transfer can never have the same sender and recipient, so these two
	// lists never overlap.
	for _, transferID := range received {
		listed = append(listed, transfers[transferID])
	}
	return listed
}

func ListTransferAudit(transferID string) []AuditRecord {
	listed := make([]AuditRecord, 0, 4)
	for _, record := range auditLog {
		if record.TransferID == transferID {
			listed = append(listed, record)
		}
	}
	return listed
}

func recordAudit(transferID string, action AuditAction, orgID string, wallet address) {
	auditLog = append(auditLog, AuditRecord{
		TransferID:     transferID,
		Action:         action,
		OrganizationID: orgID,
		Wallet:         wallet,
		Timestamp:      time.Now(),
	})
}

func recordRecallAudit(recallID string, action AuditAction, orgID string, wallet address) {
	auditLog = append(auditLog, AuditRecord{
		RecallID:       recallID,
		Action:         action,
		OrganizationID: orgID,
		Wallet:         wallet,
		Timestamp:      time.Now(),
	})
}

func requireTransfer(transferID string) Transfer {
	transfer, exists := transfers[transferID]
	if !exists {
		panic("transfer not found")
	}
	return transfer
}

// assertActiveOrganization resolves the immediate caller and requires it to be
// the wallet of an active organization, matched by ID against the stored
// organization. A caller-supplied organization ID is only ever a lookup key,
// never proof of identity.
func assertActiveOrganization(_ int, rlm realm, orgID string) (Organization, address) {
	caller := requireCaller(0, rlm)
	org, exists := organizations[orgID]
	if !exists {
		panic("organization not found")
	}
	if org.Wallet != caller {
		panic("unauthorized: organization wallet only")
	}
	if org.Status != Active {
		panic("organization is not active")
	}
	return org, caller
}

// ---- Recalls ----

func IssueRecall(cur realm, recallID, batchID, reason string, severity RecallSeverity) {
	issuedBy := assertRegulator(0, cur)

	recallID = strings.TrimSpace(recallID)
	batchID = strings.TrimSpace(batchID)
	reason = strings.TrimSpace(reason)
	if !validID(recallID) {
		panic("invalid recall ID")
	}
	if !validReason(reason) {
		panic("invalid recall reason")
	}
	if !validSeverity(severity) {
		panic("invalid recall severity")
	}
	batch, exists := batches[batchID]
	if !exists {
		panic("batch not found")
	}
	if _, exists := recalls[recallID]; exists {
		panic("duplicate recall ID")
	}
	if _, active := activeRecallByBatch[batchID]; active {
		panic("batch already has an active recall")
	}

	recalls[recallID] = Recall{
		ID:       recallID,
		BatchID:  batchID,
		Reason:   reason,
		Severity: severity,
		Status:   RecallActive,
		IssuedAt: time.Now(),
		IssuedBy: issuedBy,
	}
	recallsByBatch[batchID] = append(recallsByBatch[batchID], recallID)
	activeRecallByBatch[batchID] = recallID
	batch.Recalled = true
	batches[batchID] = batch
	// A regulator action is attributed to the regulator, not to a manufacturer
	// that merely owns the affected batch.
	recordRecallAudit(recallID, AuditRecallIssued, "", issuedBy)
}

func ClearRecall(cur realm, recallID string) {
	clearedBy := assertRegulator(0, cur)

	recall, exists := recalls[strings.TrimSpace(recallID)]
	if !exists {
		panic("recall not found")
	}
	if recall.Status != RecallActive {
		panic("recall is not active")
	}

	recall.Status = RecallCleared
	recall.ClearedAt = time.Now()
	recall.ClearedBy = clearedBy
	recalls[recall.ID] = recall
	delete(activeRecallByBatch, recall.BatchID)
	if batch, ok := batches[recall.BatchID]; ok {
		batch.Recalled = false
		batches[recall.BatchID] = batch
	}
	recordRecallAudit(recall.ID, AuditRecallCleared, "", clearedBy)
}

// ResolveRecalledTransfer is the narrow regulator override for a pending transfer
// whose batch is under an active recall. It exists so a recalled consignment can
// be unwound even when the sender is suspended and cannot cancel it itself. It
// only releases the sender's reserved quantity back to the sender's available
// balance; it never moves custody to the recipient. Outside an active recall it
// refuses to act.
func ResolveRecalledTransfer(cur realm, transferID string) {
	resolvedBy := assertRegulator(0, cur)

	transfer := requireTransfer(strings.TrimSpace(transferID))
	if _, recalled := activeRecallByBatch[transfer.BatchID]; !recalled {
		panic("batch is not under recall")
	}
	if transfer.Status != TransferPending {
		panic("transfer is not pending")
	}

	releaseReserved(transfer)
	transfer.Status = TransferCancelled
	transfer.CancelledAt = time.Now()
	transfer.CancelledBy = resolvedBy
	transfers[transfer.ID] = transfer
	// Attributed to the regulator, not to the sender whose balance moved.
	recordAudit(transfer.ID, AuditTransferRecallResolved, "", resolvedBy)
}

// AcknowledgeRecall records that the caller's organization has seen the recall.
// The organization is derived from the verified caller wallet, never supplied as
// an argument. A suspended organization may still acknowledge: reporting an
// affected batch is an obligation, not a privilege granted by active status.
func AcknowledgeRecall(cur realm, recallID string) {
	caller := requireCaller(0, cur)
	recall := requireActiveRecall(recallID)
	orgID := requireCallerOrganization(caller)
	requireRecallResponder(orgID, recall.BatchID)
	if recallAcknowledged(recall.ID, orgID) {
		panic("recall already acknowledged")
	}

	recallAcks[recall.ID] = append(recallAcks[recall.ID], RecallAcknowledgement{
		RecallID:       recall.ID,
		OrganizationID: orgID,
		Wallet:         caller,
		AcknowledgedAt: time.Now(),
	})
	recordRecallAudit(recall.ID, AuditRecallAcknowledged, orgID, caller)
}

// SubmitRecallResponse records what an affected organization reports about the
// recalled batch. The quantity arguments are self-reported: the realm stores them
// as claims and cannot verify physical quarantine, dispensing, damage or returns.
// Only LedgerHolding and Unreconciled are contract-computed facts.
func SubmitRecallResponse(cur realm, recallID string, quarantined, dispensedBeforeRecall, damaged, returned int64) {
	caller := requireCaller(0, cur)
	recall := requireActiveRecall(recallID)
	orgID := requireCallerOrganization(caller)
	requireRecallResponder(orgID, recall.BatchID)
	if quarantined < 0 || dispensedBeforeRecall < 0 || damaged < 0 || returned < 0 {
		panic("invalid response quantity")
	}
	if recallResponded(recall.ID, orgID) {
		panic("recall response already submitted")
	}

	position, _ := inventoryFor(orgID, recall.BatchID)
	holding, ok := safeQuantitySum(position.Available, position.Reserved)
	if !ok {
		panic("inventory quantity overflow")
	}
	accountedFor, ok := safeQuantitySum(quarantined, dispensedBeforeRecall, damaged, returned)
	if !ok {
		panic("response quantity overflow")
	}

	recallResponses[recall.ID] = append(recallResponses[recall.ID], RecallResponse{
		RecallID:              recall.ID,
		OrganizationID:        orgID,
		Wallet:                caller,
		LedgerHolding:         holding,
		Quarantined:           quarantined,
		DispensedBeforeRecall: dispensedBeforeRecall,
		Damaged:               damaged,
		Returned:              returned,
		Unreconciled:          holding - accountedFor,
		SubmittedAt:           time.Now(),
	})
	recordRecallAudit(recall.ID, AuditRecallResponseSubmitted, orgID, caller)
}

// safeQuantitySum adds non-negative quantities, reporting false instead of
// wrapping when an argument is negative or the total is not representable. The
// subtraction that follows reconciliation is always representable once both
// operands are, because neither can be negative.
func safeQuantitySum(quantities ...int64) (int64, bool) {
	var total int64
	for _, quantity := range quantities {
		if quantity < 0 {
			return 0, false
		}
		if total > maxQuantity-quantity {
			return 0, false
		}
		total += quantity
	}
	return total, true
}

func GetRecall(recallID string) (Recall, bool) {
	recall, exists := recalls[recallID]
	return recall, exists
}

func ListRecallsByBatch(batchID string) []Recall {
	ids := recallsByBatch[batchID]
	listed := make([]Recall, 0, len(ids))
	for _, recallID := range ids {
		recall, exists := recalls[recallID]
		if !exists {
			continue
		}
		listed = append(listed, recall)
	}
	return listed
}

func ActiveRecallForBatch(batchID string) (Recall, bool) {
	recallID, exists := activeRecallByBatch[batchID]
	if !exists {
		return Recall{}, false
	}
	recall, exists := recalls[recallID]
	return recall, exists
}

// ListRecallAcknowledgements is regulator-only. It is retained for API
// compatibility; GetRecallOversight exposes the same acknowledgement records
// publicly, so this read no longer protects their confidentiality.
func ListRecallAcknowledgements(cur realm, recallID string) []RecallAcknowledgement {
	assertRegulator(0, cur)
	records := recallAcks[recallID]
	listed := make([]RecallAcknowledgement, 0, len(records))
	for _, record := range records {
		listed = append(listed, record)
	}
	return listed
}

func ListRecallResponses(cur realm, recallID string) []RecallResponse {
	assertRegulator(0, cur)
	records := recallResponses[recallID]
	listed := make([]RecallResponse, 0, len(records))
	for _, record := range records {
		listed = append(listed, record)
	}
	return listed
}

func ListRecallAudit(cur realm, recallID string) []AuditRecord {
	assertRegulator(0, cur)
	listed := make([]AuditRecord, 0, 4)
	for _, record := range auditLog {
		if record.RecallID == recallID {
			listed = append(listed, record)
		}
	}
	return listed
}

// GetRecallOversight returns the public accountability record for a recall.
// It is non-crossing: no realm handle and no caller are required. The returned
// slices are copies, so a caller cannot mutate realm state through them.
func GetRecallOversight(recallID string) (RecallOversight, bool) {
	id := strings.TrimSpace(recallID)
	recall, exists := recalls[id]
	if !exists {
		return RecallOversight{}, false
	}

	acks := make([]RecallAcknowledgement, 0, len(recallAcks[recall.ID]))
	for _, record := range recallAcks[recall.ID] {
		acks = append(acks, record)
	}

	responses := make([]RecallResponse, 0, len(recallResponses[recall.ID]))
	for _, record := range recallResponses[recall.ID] {
		responses = append(responses, record)
	}

	audit := make([]AuditRecord, 0, 4)
	for _, record := range auditLog {
		if record.RecallID == recall.ID {
			audit = append(audit, record)
		}
	}

	return RecallOversight{
		Recall:           recall,
		Acknowledgements: acks,
		Responses:        responses,
		Audit:            audit,
	}, true
}

func requireRecall(recallID string) Recall {
	recall, exists := recalls[strings.TrimSpace(recallID)]
	if !exists {
		panic("recall not found")
	}
	return recall
}

func requireActiveRecall(recallID string) Recall {
	recall := requireRecall(recallID)
	if recall.Status != RecallActive {
		panic("recall is not active")
	}
	return recall
}

func requireCallerOrganization(caller address) string {
	orgID, exists := walletToID[caller]
	if !exists {
		panic("unauthorized: registered organization only")
	}
	return orgID
}

// requireRecallResponder limits recall reporting to organizations that hold the
// batch or that appear on an accepted transfer of it.
func requireRecallResponder(orgID, batchID string) {
	if !recallAffectsOrganization(orgID, batchID) {
		panic("organization is not affected by this recall")
	}
}

func recallAffectsOrganization(orgID, batchID string) bool {
	if position, exists := inventoryFor(orgID, batchID); exists && position.Available+position.Reserved > 0 {
		return true
	}
	for _, transfer := range transfers {
		if transfer.BatchID != batchID || transfer.Status != TransferAccepted {
			continue
		}
		if transfer.SenderID == orgID || transfer.RecipientID == orgID {
			return true
		}
	}
	return false
}

func recallAcknowledged(recallID, orgID string) bool {
	for _, record := range recallAcks[recallID] {
		if record.OrganizationID == orgID {
			return true
		}
	}
	return false
}

func recallResponded(recallID, orgID string) bool {
	for _, record := range recallResponses[recallID] {
		if record.OrganizationID == orgID {
			return true
		}
	}
	return false
}

func recallSummary(recall Recall) RecallSummary {
	return RecallSummary{
		RecallID:  recall.ID,
		Reason:    recall.Reason,
		Severity:  recall.Severity,
		Status:    recall.Status,
		IssuedAt:  recall.IssuedAt,
		IssuedBy:  recall.IssuedBy,
		ClearedAt: recall.ClearedAt,
		ClearedBy: recall.ClearedBy,
	}
}

func validReason(reason string) bool {
	return len(reason) > 0 && len(reason) <= maxReasonLength
}

func validSeverity(severity RecallSeverity) bool {
	switch severity {
	case RecallSeverityLow, RecallSeverityMedium, RecallSeverityHigh, RecallSeverityCritical:
		return true
	}
	return false
}
