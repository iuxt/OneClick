package main

import (
	"archive/zip"
	"bufio"
	"bytes"
	"crypto"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"slices"
	"time"

	"github.com/ProtonMail/go-crypto/openpgp/armor"
	pgpErrors "github.com/ProtonMail/go-crypto/openpgp/errors"
	"github.com/ProtonMail/go-crypto/openpgp/packet"
	openpgp "github.com/ProtonMail/go-crypto/openpgp/v2"
)

func protect(req request, keys openpgp.EntityList) error {
	var recipients, signers []*openpgp.Entity
	for _, id := range req.Recipients {
		key := findKey(keys, id)
		if key == nil {
			return errKeyNotFound
		}
		recipients = append(recipients, key)
	}
	config := &packet.Config{DefaultCipher: packet.CipherAES256, S2KCount: 65011712}
	if req.SigningKey != "" {
		entity := findKey(keys, req.SigningKey)
		if entity == nil {
			return errKeyNotFound
		}
		signer, ok := signingKey(entity, time.Now())
		if !ok {
			return fmt.Errorf("no usable private signing key")
		}
		if signer.PrivateKey.Encrypted {
			if req.SigningPassphrase == "" {
				return errSigningPassphrase
			}
			if err := signer.PrivateKey.Decrypt([]byte(req.SigningPassphrase)); err != nil {
				return fmt.Errorf("could not unlock the private signing key: %w", err)
			}
		}
		config.SigningKeyId = signer.PublicKey.KeyId
		signers = append(signers, entity)
	}
	encrypt := len(recipients) > 0 || req.Password != ""
	if len(req.Files) == 0 || (!encrypt && (len(signers) == 0 || len(req.Files) != 1)) {
		return fmt.Errorf("invalid OpenPGP operation")
	}
	if encrypt && req.CompressZIP {
		config.DefaultCompressionAlgo = packet.CompressionZIP
		config.CompressionConfig = &packet.CompressionConfig{Level: 6}
		now := config.Now()
		config.Time = func() time.Time { return now }
		// go-crypto silently falls back to uncompressed output if a recipient omits ZIP.
		for _, recipient := range recipients {
			selfSignature, _ := recipient.PrimarySelfSignature(now, config)
			if selfSignature != nil && !slices.Contains(selfSignature.PreferredCompression, uint8(packet.CompressionZIP)) {
				return errZIPCompressionUnsupported
			}
		}
	}

	file, err := createOutput(req.Output)
	if err != nil {
		return err
	}
	defer file.Close()
	var raw io.Writer = file
	var armored io.WriteCloser
	if req.Armor {
		armorType := openpgp.MessageType
		if !encrypt {
			armorType = openpgp.SignatureType
		}
		armored, err = armor.Encode(file, armorType, nil)
		if err != nil {
			return err
		}
		raw = armored
	}
	var writer io.WriteCloser
	if encrypt {
		fileName := req.FileName
		if len(fileName) > 255 {
			fileName = ""
		}
		params := &openpgp.EncryptParams{
			Signers: signers, Config: config,
			Hints: &openpgp.FileHints{FileName: fileName},
		}
		if len(recipients) == 0 {
			writer, err = openpgp.SymmetricallyEncryptWithParams([]byte(req.Password), raw, params)
		} else {
			if req.Password != "" {
				params.Passwords = [][]byte{[]byte(req.Password)}
			}
			writer, err = openpgp.EncryptWithParams(raw, recipients, nil, params)
		}
	} else {
		writer, err = openpgp.DetachSignWriter(raw, signers, &openpgp.SignParams{Config: config})
	}
	if err != nil {
		return err
	}
	if len(req.Files) == 1 {
		err = copyRegular(writer, req.Files[0])
	} else {
		err = writeZIP(writer, req.Files)
	}
	if err != nil {
		return err
	}
	if err := writer.Close(); err != nil {
		return err
	}
	if armored != nil {
		if err := armored.Close(); err != nil {
			return err
		}
	}
	return file.Close()
}

func copyRegular(dst io.Writer, path string) error {
	src, err := openRegular(path)
	if err != nil {
		return err
	}
	defer src.Close()
	_, err = io.Copy(dst, src)
	return err
}

func writeZIP(dst io.Writer, paths []string) error {
	archive := zip.NewWriter(dst)
	for _, path := range paths {
		if err := addZIPFile(archive, path); err != nil {
			return err
		}
	}
	return archive.Close()
}

func addZIPFile(archive *zip.Writer, path string) error {
	file, err := openRegular(path)
	if err != nil {
		return err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return err
	}
	header, err := zip.FileInfoHeader(info)
	if err != nil {
		return err
	}
	header.Name = "./" + filepath.Base(path)
	header.Method = zip.Deflate
	entry, err := archive.CreateHeader(header)
	if err != nil {
		return err
	}
	_, err = io.Copy(entry, file)
	return err
}

type signatureInfo struct {
	KeyID       string `json:"keyID"`
	Identity    string `json:"identity,omitempty"`
	Status      string `json:"status"`
	Fingerprint string `json:"fingerprint,omitempty"`
}

type decryptionReport struct {
	RecipientIDs     []string        `json:"recipientIDs"`
	Signatures       []signatureInfo `json:"signatures"`
	FileName         string          `json:"fileName,omitempty"`
	Symmetric        bool            `json:"symmetric"`
	NeedsPassphrase  bool            `json:"needsPassphrase"`
	MissingSecretKey bool            `json:"missingSecretKey"`
	IntegrityFailed  bool            `json:"integrityFailed"`
	InvalidData      bool            `json:"invalidData"`
	HasEncryptedData bool            `json:"hasEncryptedData"`
	HasPlaintext     bool            `json:"hasPlaintext"`
	Diagnostics      string          `json:"diagnostics"`
}

var errPassphrase = errors.New("a correct passphrase is required")

func messageReader(input io.Reader) (io.Reader, error) {
	buffered := bufio.NewReader(input)
	marker, err := buffered.Peek(1)
	if err != nil {
		return nil, err
	}
	if marker[0]&0x80 != 0 {
		return buffered, nil
	}
	block, err := armor.Decode(buffered)
	if err != nil {
		return nil, err
	}
	if block.Type != openpgp.MessageType {
		return nil, fmt.Errorf("expected an OpenPGP message")
	}
	return block.Body, nil
}

// Stop at the encryption packet header. Recipient and password metadata can
// be inspected without unlocking a key or reading the encrypted body.
func inspectMessage(input io.Reader, report *decryptionReport) ([]*packet.EncryptedKey, error) {
	source, err := messageReader(input)
	if err != nil {
		return nil, err
	}
	packets := packet.NewCheckReader(source)
	var envelopes []*packet.EncryptedKey
	for {
		p, err := packets.Next()
		if err != nil {
			return nil, err
		}
		switch p := p.(type) {
		case *packet.Marker, packet.Padding:
			continue
		case *packet.EncryptedKey:
			report.RecipientIDs = append(report.RecipientIDs, keyID(p.KeyId))
			envelopes = append(envelopes, p)
		case *packet.SymmetricKeyEncrypted:
			report.Symmetric = true
		case *packet.SymmetricallyEncrypted:
			report.HasEncryptedData = true
			if !p.IntegrityProtected {
				return nil, fmt.Errorf("message is not integrity protected")
			}
			return envelopes, nil
		case *packet.AEADEncrypted:
			report.HasEncryptedData = true
			return envelopes, nil
		default:
			return nil, fmt.Errorf("expected encrypted OpenPGP data")
		}
	}
}

func inspectFile(req request, keys openpgp.EntityList) (*decryptionReport, error) {
	input, err := openRegular(req.Input)
	if err != nil {
		return nil, err
	}
	defer input.Close()
	report := &decryptionReport{RecipientIDs: []string{}, Signatures: []signatureInfo{}}
	envelopes, err := inspectMessage(input, report)
	if err != nil {
		report.InvalidData = true
		report.Diagnostics = err.Error()
		return report, nil
	}

	report.NeedsPassphrase = report.Symmetric
	for _, envelope := range envelopes {
		for _, entity := range keys.EntitiesById(envelope.KeyId) {
			// Match the decryptor's key selection, including expired keys for old messages.
			for _, key := range entity.DecryptionKeys(envelope.KeyId, time.Time{}, nil) {
				if !hasSecret(key.PrivateKey) || key.PublicKey.PubKeyAlgo != envelope.Algo ||
					(envelope.KeyId != 0 && key.PublicKey.KeyId != envelope.KeyId) ||
					(len(envelope.KeyFingerprint) != 0 && !bytes.Equal(key.PublicKey.Fingerprint, envelope.KeyFingerprint)) {
					continue
				}
				if !key.PrivateKey.Encrypted {
					report.NeedsPassphrase = false
					return report, nil
				}
				report.NeedsPassphrase = true
			}
		}
	}
	report.MissingSecretKey = !report.NeedsPassphrase
	return report, nil
}

func decrypt(req request, keys openpgp.EntityList) (*decryptionReport, error) {
	input, err := openRegular(req.Input)
	if err != nil {
		return nil, err
	}
	defer input.Close()
	report := &decryptionReport{RecipientIDs: []string{}, Signatures: []signatureInfo{}}
	source, err := messageReader(input)
	if err != nil {
		report.InvalidData = true
		report.Diagnostics = err.Error()
		return report, nil
	}

	tried := false
	// Accept legacy SHA-1 signatures on incoming files while retaining the
	// library's other default message hash restrictions.
	config := &packet.Config{RejectMessageHashAlgorithms: map[crypto.Hash]bool{
		crypto.MD5:       true,
		crypto.RIPEMD160: true,
	}}
	message, err := openpgp.ReadMessage(source, keys, func(candidates []openpgp.Key, symmetric bool) ([]byte, error) {
		if req.Password == "" || tried {
			return nil, errPassphrase
		}
		tried = true
		for _, candidate := range candidates {
			if hasSecret(candidate.PrivateKey) && candidate.PrivateKey.Encrypted {
				_ = candidate.PrivateKey.Decrypt([]byte(req.Password))
			}
		}
		if symmetric {
			return []byte(req.Password), nil
		}
		return nil, nil
	}, config)
	if err != nil {
		// ReadMessage gives no metadata on a failed unlock.
		if _, seekErr := input.Seek(0, io.SeekStart); seekErr == nil {
			_, _ = inspectMessage(input, report)
		}
		report.Diagnostics = err.Error()
		switch {
		case errors.Is(err, errPassphrase):
			report.NeedsPassphrase = true
		case errors.Is(err, pgpErrors.ErrKeyIncorrect):
			report.NeedsPassphrase = report.Symmetric
			report.MissingSecretKey = !report.Symmetric
		case errors.Is(err, pgpErrors.ErrAEADTagVerification):
			report.IntegrityFailed = true
		default:
			report.InvalidData = !report.HasEncryptedData
		}
		return report, nil
	}
	report.HasEncryptedData = message.IsEncrypted
	if !message.IsEncrypted {
		report.InvalidData = true
		report.Diagnostics = "Expected encrypted OpenPGP data."
		return report, nil
	}
	report.Symmetric = message.IsSymmetricallyEncrypted
	for _, id := range message.EncryptedToKeyIds {
		report.RecipientIDs = append(report.RecipientIDs, keyID(id))
	}
	report.FileName = message.LiteralData.FileName
	out, err := createOutput(req.Output)
	if err != nil {
		return nil, err
	}
	defer out.Close()
	// Reading to EOF is required for the library to check authenticated encryption
	// and embedded signatures. Swift publishes this staged file only on success.
	if _, err := io.Copy(out, message.UnverifiedBody); err != nil {
		var pathError *os.PathError
		if errors.As(err, &pathError) {
			return nil, err
		}
		report.IntegrityFailed = true
		report.Diagnostics = err.Error()
		return report, nil
	}
	if err := out.Close(); err != nil {
		return nil, err
	}
	report.HasPlaintext = true
	for _, candidate := range message.SignatureCandidates {
		info, acceptable := describeSignature(candidate)
		report.Signatures = append(report.Signatures, info)
		if !acceptable {
			report.HasPlaintext = false
			report.Diagnostics = candidate.SignatureError.Error()
		}
	}
	return report, nil
}

func verifyDetached(req request, keys openpgp.EntityList) (*decryptionReport, error) {
	input, err := openRegular(req.Input)
	if err != nil {
		return nil, err
	}
	defer input.Close()
	signature, err := openRegular(req.Signature)
	if err != nil {
		return nil, err
	}
	defer signature.Close()
	buffered := bufio.NewReader(signature)
	first, err := buffered.Peek(1)
	if err != nil {
		return nil, err
	}
	var body io.Reader = buffered
	if first[0]&0x80 == 0 {
		block, err := armor.Decode(buffered)
		if err != nil || block.Type != openpgp.SignatureType {
			return nil, fmt.Errorf("expected a detached OpenPGP signature")
		}
		body = block.Body
	}
	message, err := openpgp.VerifyDetachedSignatureReader(keys, input, body, nil)
	if err != nil {
		return nil, err
	}
	// The library finalizes each signature only after the signed file reaches EOF.
	if _, err := io.Copy(io.Discard, message.UnverifiedBody); err != nil {
		return nil, err
	}
	report := &decryptionReport{RecipientIDs: []string{}, Signatures: []signatureInfo{}}
	for _, candidate := range message.SignatureCandidates {
		info, _ := describeSignature(candidate)
		if candidate.SignedBy == nil && candidate.SignatureError == nil {
			info.Status = "unknownSigner"
		}
		report.Signatures = append(report.Signatures, info)
	}
	return report, nil
}

func describeSignature(candidate *openpgp.SignatureCandidate) (signatureInfo, bool) {
	info := signatureInfo{KeyID: keyID(candidate.IssuerKeyId)}
	fpr := candidate.IssuerFingerprint
	if candidate.CorrespondingSig != nil && len(candidate.CorrespondingSig.IssuerFingerprint) > 0 {
		fpr = candidate.CorrespondingSig.IssuerFingerprint
	}
	if candidate.SignedBy != nil {
		fpr = candidate.SignedBy.PublicKey.Fingerprint
		_, identity := candidate.SignedBy.Entity.PrimaryIdentity(time.Now(), nil)
		if identity != nil {
			info.Identity = identity.Name
		}
	}
	info.Fingerprint = upperHex(fpr)
	err := candidate.SignatureError
	switch {
	case err == nil && candidate.HashAlgorithm == crypto.SHA1:
		info.Status = "validSHA1"
	case err == nil:
		info.Status = "valid"
	case errors.Is(err, pgpErrors.ErrUnknownIssuer):
		info.Status = "unknownSigner"
	case errors.Is(err, pgpErrors.ErrSignatureExpired):
		info.Status = "expiredSignature"
	case errors.Is(err, pgpErrors.ErrKeyExpired):
		info.Status = "expiredKey"
	case errors.Is(err, pgpErrors.ErrKeyRevoked):
		info.Status = "revokedKey"
	default:
		info.Status = "invalid"
		return info, false
	}
	return info, true
}
