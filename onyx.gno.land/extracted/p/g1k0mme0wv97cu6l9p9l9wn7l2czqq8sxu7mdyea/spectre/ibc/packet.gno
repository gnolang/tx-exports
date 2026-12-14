// Package ibc holds the IBC core v2 data shared by the Router realm, its
// applications and its light clients: ibc-go v10's Packet, Payload and
// Acknowledgement with their protobuf encoding, ICS24 v2 keys and commitment
// values, and the application and light-client interfaces.
package ibc

import (
	"errors"
	"regexp"
	"strconv"
	"strings"
)

// Payload mirrors ibc.core.channel.v2.Payload.
type Payload struct {
	SourcePort      string
	DestinationPort string
	Version         string
	Encoding        string
	Value           []byte
}

// Packet mirrors ibc.core.channel.v2.Packet. TimeoutTimestamp is in seconds.
type Packet struct {
	Sequence          uint64
	SourceClient      string
	DestinationClient string
	TimeoutTimestamp  uint64
	Payloads          []Payload
}

// Acknowledgement mirrors ibc.core.channel.v2.Acknowledgement.
type Acknowledgement struct {
	AppAcknowledgements [][]byte
}

// MaximumPayloadsSize is ibc-go's limit on the combined payload values.
const MaximumPayloadsSize = 262144

var validID = regexp.MustCompile(`^[a-zA-Z0-9\.\_\+\-\#\[\]\<\>]+$`)

// clientIDFormat is ibc-go's `{client-type}-{N}` format.
var clientIDFormat = regexp.MustCompile(`^\w+([\w-]+\w)?-[0-9]{1,20}$`)

func validateIdentifier(id string, min, max int) error {
	if strings.TrimSpace(id) == "" {
		return errors.New("identifier cannot be blank")
	}
	if len(id) < min || len(id) > max {
		return errors.New("identifier " + id + " has invalid length: must be between " +
			strconv.Itoa(min) + "-" + strconv.Itoa(max) + " characters")
	}
	if !validID.MatchString(id) {
		return errors.New("identifier " + id + " contains invalid characters")
	}
	return nil
}

// ValidateClientID applies ibc-go's ClientIdentifierValidator and the
// `{client-type}-{N}` format required by MsgRegisterCounterparty.
func ValidateClientID(id string) error {
	if err := validateIdentifier(id, 4, 64); err != nil {
		return err
	}
	if !clientIDFormat.MatchString(id) {
		return errors.New("client id " + id + " is not in format {client-type}-{N}")
	}
	if _, err := strconv.ParseUint(id[strings.LastIndex(id, "-")+1:], 10, 64); err != nil {
		return errors.New("client id " + id + " has an invalid sequence")
	}
	return nil
}

// ValidateBasic mirrors ibc-go v10's Packet.ValidateBasic.
func (p Packet) ValidateBasic() error {
	if len(p.Payloads) != 1 {
		return errors.New("payloads must contain exactly one payload")
	}
	total := 0
	for _, pd := range p.Payloads {
		if err := pd.ValidateBasic(); err != nil {
			return errors.New("invalid payload: " + err.Error())
		}
		total += len(pd.Value)
	}
	if total > MaximumPayloadsSize {
		return errors.New("packet data bytes cannot exceed " + strconv.Itoa(MaximumPayloadsSize) + " bytes")
	}
	// ibc-go validates packet client ids with ChannelIdentifierValidator (8-64).
	if err := validateIdentifier(p.SourceClient, 8, 64); err != nil {
		return errors.New("invalid source id: " + err.Error())
	}
	if err := validateIdentifier(p.DestinationClient, 8, 64); err != nil {
		return errors.New("invalid destination id: " + err.Error())
	}
	if p.Sequence == 0 {
		return errors.New("packet sequence cannot be 0")
	}
	if p.TimeoutTimestamp == 0 {
		return errors.New("packet timeout timestamp cannot be 0")
	}
	return nil
}

// ValidateBasic mirrors ibc-go v10's Payload.ValidateBasic.
func (p Payload) ValidateBasic() error {
	if err := validateIdentifier(p.SourcePort, 2, 128); err != nil {
		return errors.New("invalid source port: " + err.Error())
	}
	if err := validateIdentifier(p.DestinationPort, 2, 128); err != nil {
		return errors.New("invalid destination port: " + err.Error())
	}
	if strings.TrimSpace(p.Version) == "" {
		return errors.New("payload version cannot be empty")
	}
	if strings.TrimSpace(p.Encoding) == "" {
		return errors.New("payload encoding cannot be empty")
	}
	if len(p.Value) == 0 {
		return errors.New("payload value cannot be empty")
	}
	return nil
}

// Validate mirrors ibc-go v10's Acknowledgement.Validate.
func (a Acknowledgement) Validate() error {
	if len(a.AppAcknowledgements) != 1 {
		return errors.New("app acknowledgements must be of length one")
	}
	for _, ack := range a.AppAcknowledgements {
		if len(ack) == 0 {
			return errors.New("app acknowledgement cannot be empty")
		}
	}
	return nil
}
