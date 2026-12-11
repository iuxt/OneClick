package main

import (
	"bytes"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/ProtonMail/go-crypto/openpgp/armor"
	pgpErrors "github.com/ProtonMail/go-crypto/openpgp/errors"
	"github.com/ProtonMail/go-crypto/openpgp/packet"
	openpgp "github.com/ProtonMail/go-crypto/openpgp/v2"
	"golang.org/x/sys/unix"
)

const keyringName = "keyring.pgp"
const maxImportSize = 32 << 20

type identityInfo struct {
	Value  string `json:"value"`
	Usable bool   `json:"usable"`
}

type keyInfo struct {
	Fingerprint         string         `json:"fingerprint"`
	KeyID               string         `json:"keyID"`
	SubkeyIDs           []string       `json:"subkeyIDs"`
	Created             int64          `json:"created"`
	Expires             *int64         `json:"expires"`
	Validity            string         `json:"validity"`
	CanEncrypt          bool           `json:"canEncrypt"`
	CanSign             bool           `json:"canSign"`
	HasSecret           bool           `json:"hasSecret"`
	HasEncryptionSecret bool           `json:"hasEncryptionSecret"`
	Identities          []identityInfo `json:"identities"`
}

func fingerprint(key *packet.PublicKey) string { return upperHex(key.Fingerprint) }
func upperHex(value []byte) string             { return strings.ToUpper(hex.EncodeToString(value)) }
func keyID(id uint64) string                   { return fmt.Sprintf("%016X", id) }

func findKey(keys openpgp.EntityList, id string) *openpgp.Entity {
	for _, key := range keys {
		if strings.EqualFold(fingerprint(key.PrimaryKey), id) {
			return key
		}
	}
	return nil
}

func hasSecret(key *packet.PrivateKey) bool { return key != nil && !key.Dummy() }

func signingKey(entity *openpgp.Entity, now time.Time) (openpgp.Key, bool) {
	if key, ok := entity.SigningKey(now, nil); ok && hasSecret(key.PrivateKey) {
		return key, true
	}
	// Public-only signing subkeys can coexist with a usable private primary key.
	for _, candidate := range (openpgp.EntityList{entity}).KeysById(0) {
		if hasSecret(candidate.PrivateKey) {
			if key, ok := entity.SigningKeyById(now, candidate.PublicKey.KeyId, nil); ok {
				return key, true
			}
		}
	}
	return openpgp.Key{}, false
}

func describeKeys(keys openpgp.EntityList) []keyInfo {
	now := time.Now()
	result := make([]keyInfo, 0, len(keys))
	for _, entity := range keys {
		info := keyInfo{
			Fingerprint: fingerprint(entity.PrimaryKey),
			KeyID:       keyID(entity.PrimaryKey.KeyId),
			Created:     entity.PrimaryKey.CreationTime.Unix(),
			Validity:    "valid",
			HasSecret:   hasSecret(entity.PrivateKey),
			Identities:  []identityInfo{},
			SubkeyIDs:   []string{},
		}
		selfSig, err := entity.VerifyPrimaryKey(now, nil)
		switch {
		case errors.Is(err, pgpErrors.ErrKeyRevoked):
			info.Validity = "revoked"
		case errors.Is(err, pgpErrors.ErrKeyExpired):
			info.Validity = "expired"
		case err != nil:
			info.Validity = "invalid"
		}
		if selfSig == nil {
			selfSig, _ = entity.PrimarySelfSignature(time.Time{}, nil)
		}
		if selfSig != nil && selfSig.KeyLifetimeSecs != nil && *selfSig.KeyLifetimeSecs != 0 {
			expiry := info.Created + int64(*selfSig.KeyLifetimeSecs)
			info.Expires = &expiry
		}
		_, primary := entity.PrimaryIdentity(now, nil)
		if primary != nil {
			info.Identities = append(info.Identities, identityInfo{primary.Name, true})
		}
		var others []string
		for name, identity := range entity.Identities {
			if identity != primary {
				others = append(others, name)
			}
		}
		sort.Strings(others)
		for _, name := range others {
			_, err := entity.Identities[name].Verify(now, nil)
			info.Identities = append(info.Identities, identityInfo{name, err == nil})
		}
		for _, subkey := range entity.Subkeys {
			info.SubkeyIDs = append(info.SubkeyIDs, keyID(subkey.PublicKey.KeyId))
			info.HasSecret = info.HasSecret || hasSecret(subkey.PrivateKey)
		}
		encryption, ok := entity.EncryptionKey(now, nil)
		info.CanEncrypt = ok
		info.HasEncryptionSecret = ok && hasSecret(encryption.PrivateKey)
		_, info.CanSign = signingKey(entity, now)
		result = append(result, info)
	}
	return result
}

func generateKey(req request) (*openpgp.Entity, error) {
	if req.Password == "" || req.Years < 0 || req.Years > 2 {
		return nil, fmt.Errorf("invalid key generation parameters")
	}
	config := &packet.Config{
		Algorithm:              packet.PubKeyAlgoEdDSA,
		Curve:                  packet.Curve25519,
		DefaultCipher:          packet.CipherAES256,
		DefaultCompressionAlgo: packet.CompressionZIP,
		KeyLifetimeSecs:        uint32(req.Years * 365 * 24 * 60 * 60),
		S2KCount:               65011712,
	}
	entity, err := openpgp.NewEntity(req.Name, "", req.Email, config)
	if err != nil {
		return nil, err
	}
	if err := entity.EncryptPrivateKeys([]byte(req.Password), config); err != nil {
		return nil, err
	}
	return entity, nil
}

func openRegular(path string) (*os.File, error) {
	fd, err := unix.Open(path, unix.O_RDONLY|unix.O_NOFOLLOW|unix.O_NONBLOCK|unix.O_CLOEXEC, 0)
	if err != nil {
		return nil, err
	}
	file := os.NewFile(uintptr(fd), path)
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		file.Close()
		return nil, fmt.Errorf("expected a regular file")
	}
	return file, nil
}

func readImport(path string) (openpgp.EntityList, error) {
	file, err := openRegular(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, maxImportSize+1))
	if err != nil {
		return nil, err
	}
	if len(data) > maxImportSize {
		return nil, fmt.Errorf("OpenPGP key file exceeds 32 MiB")
	}
	if len(data) == 0 || data[0]&0x80 != 0 {
		return readKeys(bytes.NewReader(data))
	}
	// The armor reader buffers ahead, so give it exactly one block at a time.
	var keys openpgp.EntityList
	for data = bytes.TrimSpace(data); len(data) > 0; data = bytes.TrimSpace(data) {
		data = bytes.TrimPrefix(data, []byte{0xef, 0xbb, 0xbf})
		var footer []byte
		switch {
		case bytes.HasPrefix(data, []byte("-----BEGIN PGP PUBLIC KEY BLOCK-----")):
			footer = []byte("-----END PGP PUBLIC KEY BLOCK-----")
		case bytes.HasPrefix(data, []byte("-----BEGIN PGP PRIVATE KEY BLOCK-----")):
			footer = []byte("-----END PGP PRIVATE KEY BLOCK-----")
		default:
			return nil, fmt.Errorf("expected an OpenPGP public or private key block")
		}
		end := bytes.Index(data, footer)
		if end == -1 {
			return nil, fmt.Errorf("incomplete OpenPGP key block")
		}
		block, err := armor.Decode(bytes.NewReader(data[:end+len(footer)]))
		if err != nil {
			return nil, err
		}
		entities, err := readKeys(block.Body)
		if err != nil {
			return nil, err
		}
		keys = append(keys, entities...)
		data = data[end+len(footer):]
	}
	if len(keys) == 0 {
		return nil, fmt.Errorf("no OpenPGP keys found")
	}
	return keys, nil
}

func readKeys(input io.Reader) (openpgp.EntityList, error) {
	var keys openpgp.EntityList
	packets := packet.NewReader(input)
	for {
		entity, err := openpgp.ReadEntity(packets)
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, err
		}
		keys = append(keys, entity)
	}
	if len(keys) == 0 {
		return nil, fmt.Errorf("no OpenPGP keys found")
	}
	return keys, nil
}

func loadKeys(home string) (openpgp.EntityList, error) {
	file, err := openRegular(filepath.Join(home, keyringName))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return readKeys(file)
}

func updateKeys(home string, added ...*openpgp.Entity) error {
	return editKeyring(home, func(keys openpgp.EntityList) (openpgp.EntityList, error) {
		for _, key := range added {
			if existing := findKey(keys, fingerprint(key.PrimaryKey)); existing != nil {
				mergeKey(existing, key)
			} else {
				keys = append(keys, key)
			}
		}
		return keys, nil
	})
}

func deleteKey(home, id string) error {
	return editKeyring(home, func(keys openpgp.EntityList) (openpgp.EntityList, error) {
		remaining := slices.DeleteFunc(keys, func(key *openpgp.Entity) bool {
			return strings.EqualFold(fingerprint(key.PrimaryKey), id)
		})
		if len(remaining) == len(keys) {
			return nil, errKeyNotFound
		}
		return remaining, nil
	})
}

func editKeyring(home string, edit func(openpgp.EntityList) (openpgp.EntityList, error)) error {
	if err := os.MkdirAll(home, 0700); err != nil {
		return err
	}
	lock, err := os.OpenFile(filepath.Join(home, "keyring.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := unix.Flock(int(lock.Fd()), unix.LOCK_EX); err != nil {
		return err
	}
	keys, err := loadKeys(home)
	if err != nil {
		return err
	}
	keys, err = edit(keys)
	if err != nil {
		return err
	}
	keyring := filepath.Join(home, keyringName)
	if len(keys) == 0 {
		return os.Remove(keyring)
	}
	staged, err := os.CreateTemp(home, ".keyring-*")
	if err != nil {
		return err
	}
	defer os.Remove(staged.Name())
	defer staged.Close()
	for _, entity := range keys {
		if err := writeKey(staged, entity); err != nil {
			return err
		}
	}
	if err := staged.Sync(); err != nil {
		return err
	}
	if err := staged.Close(); err != nil {
		return err
	}
	return os.Rename(staged.Name(), keyring)
}

func exportKey(req request, key *openpgp.Entity) error {
	if key == nil {
		return errKeyNotFound
	}
	file, err := createOutput(req.Output)
	if err != nil {
		return err
	}
	defer file.Close()
	armored, err := armor.Encode(file, openpgp.PublicKeyType, nil)
	if err != nil {
		return err
	}
	if err := key.Serialize(armored); err != nil {
		return err
	}
	if err := armored.Close(); err != nil {
		return err
	}
	return file.Close()
}

// Preserve certificates and revocations across imports of older public exports
// or newer private exports. A public-only update must not remove private keys.
func mergeKey(existing, incoming *openpgp.Entity) {
	existing.PrivateKey = mergeSecret(existing.PrivateKey, incoming.PrivateKey)
	existing.Revocations = mergeSignatures(existing.Revocations, incoming.Revocations)
	existing.DirectSignatures = mergeSignatures(existing.DirectSignatures, incoming.DirectSignatures)
	for name, identity := range incoming.Identities {
		if current := existing.Identities[name]; current != nil {
			current.SelfCertifications = mergeSignatures(current.SelfCertifications, identity.SelfCertifications)
			current.OtherCertifications = mergeSignatures(current.OtherCertifications, identity.OtherCertifications)
			current.Revocations = mergeSignatures(current.Revocations, identity.Revocations)
		} else {
			identity.Primary = existing
			existing.Identities[name] = identity
		}
	}
	subkeys := make(map[string]int)
	for i := range existing.Subkeys {
		current := &existing.Subkeys[i]
		subkeys[fingerprint(current.PublicKey)] = i
	}
	for _, subkey := range incoming.Subkeys {
		id := fingerprint(subkey.PublicKey)
		if index, ok := subkeys[id]; ok {
			current := &existing.Subkeys[index]
			current.PrivateKey = mergeSecret(current.PrivateKey, subkey.PrivateKey)
			current.Bindings = mergeSignatures(current.Bindings, subkey.Bindings)
			current.Revocations = mergeSignatures(current.Revocations, subkey.Revocations)
		} else {
			subkey.Primary = existing
			subkeys[id] = len(existing.Subkeys)
			existing.Subkeys = append(existing.Subkeys, subkey)
		}
	}
}

func mergeSecret(current, incoming *packet.PrivateKey) *packet.PrivateKey {
	if current == nil || (hasSecret(incoming) && (!hasSecret(current) || (!current.Encrypted && incoming.Encrypted))) {
		return incoming
	}
	return current
}

func mergeSignatures(current, incoming []*packet.VerifiableSignature) []*packet.VerifiableSignature {
	if len(incoming) == 0 {
		return current
	}
	seen := make(map[string]bool)
	for _, sig := range current {
		var data bytes.Buffer
		if sig.Packet.Serialize(&data) == nil {
			seen[data.String()] = true
		}
	}
	for _, sig := range incoming {
		var data bytes.Buffer
		if sig.Packet.Serialize(&data) != nil || !seen[data.String()] {
			current = append(current, sig)
			seen[data.String()] = true
		}
	}
	return current
}

// Keys may contain a mixture of private and public-only subkeys. Serializing
// the components individually preserves both without re-signing any of them.
func writeKey(output io.Writer, entity *openpgp.Entity) error {
	var err error
	if entity.PrivateKey != nil {
		err = entity.PrivateKey.Serialize(output)
	} else {
		err = entity.PrimaryKey.Serialize(output)
	}
	if err != nil {
		return err
	}
	for _, group := range [][]*packet.VerifiableSignature{entity.Revocations, entity.DirectSignatures} {
		for _, sig := range group {
			if err := sig.Packet.Serialize(output); err != nil {
				return err
			}
		}
	}
	for _, identity := range entity.Identities {
		if err := identity.Serialize(output); err != nil {
			return err
		}
	}
	for _, subkey := range entity.Subkeys {
		if err := subkey.Serialize(output, subkey.PrivateKey != nil); err != nil {
			return err
		}
	}
	return nil
}
