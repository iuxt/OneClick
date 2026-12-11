package main

import (
	"bytes"
	"crypto"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/ProtonMail/go-crypto/openpgp/packet"
	openpgp "github.com/ProtonMail/go-crypto/openpgp/v2"
)

func TestProtectZIPCompression(t *testing.T) {
	const password = "test passphrase"
	recipient, err := generateKey(request{Name: "ZIP Recipient", Password: password})
	if err != nil {
		t.Fatal(err)
	}
	if err := recipient.DecryptPrivateKeys([]byte(password)); err != nil {
		t.Fatal(err)
	}
	legacy, err := openpgp.NewEntity("Recipient without ZIP", "", "", &packet.Config{
		Algorithm: packet.PubKeyAlgoEdDSA,
	})
	if err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	source := filepath.Join(root, "message.txt")
	if err := os.WriteFile(source, []byte("test message"), 0600); err != nil {
		t.Fatal(err)
	}

	for _, compressZIP := range []bool{false, true} {
		output := filepath.Join(t.TempDir(), "message.pgp")
		req := request{
			Recipients: []string{fingerprint(recipient.PrimaryKey)},
			Files:      []string{source}, FileName: filepath.Base(source),
			Output: output, CompressZIP: compressZIP,
		}
		if err := protect(req, openpgp.EntityList{recipient}); err != nil {
			t.Fatal(err)
		}
		ciphertext, err := os.ReadFile(output)
		if err != nil {
			t.Fatal(err)
		}
		packets := packet.NewReader(bytes.NewReader(ciphertext))
		session, err := packets.Next()
		if err != nil {
			t.Fatal(err)
		}
		encryptedKey := session.(*packet.EncryptedKey)
		if err := encryptedKey.Decrypt(recipient.Subkeys[0].PrivateKey, nil); err != nil {
			t.Fatal(err)
		}
		data, err := packets.Next()
		if err != nil {
			t.Fatal(err)
		}
		plaintext, err := data.(*packet.SymmetricallyEncrypted).Decrypt(encryptedKey.CipherFunc, encryptedKey.Key)
		if err != nil {
			t.Fatal(err)
		}
		payload, err := packet.Read(plaintext)
		if err != nil {
			t.Fatal(err)
		}
		if _, compressed := payload.(*packet.Compressed); compressed != compressZIP {
			t.Fatalf("CompressZIP=%t produced %T", compressZIP, payload)
		}
	}

	output := filepath.Join(root, "unsupported.pgp")
	err = protect(request{
		Recipients: []string{fingerprint(recipient.PrimaryKey), fingerprint(legacy.PrimaryKey)},
		Files:      []string{source}, Output: output, CompressZIP: true,
	}, openpgp.EntityList{recipient, legacy})
	if !errors.Is(err, errZIPCompressionUnsupported) {
		t.Fatalf("expected a ZIP preference error, got %v", err)
	}
	if _, err := os.Stat(output); !os.IsNotExist(err) {
		t.Fatalf("ZIP preference error should leave no output, got stat error %v", err)
	}
}

func TestInspectEncryptedFileWithHiddenRecipient(t *testing.T) {
	key, err := openpgp.NewEntity("Test Key", "", "test@example.test", &packet.Config{Algorithm: packet.PubKeyAlgoEdDSA})
	if err != nil {
		t.Fatal(err)
	}
	keys := openpgp.EntityList{key}
	var ciphertext bytes.Buffer
	if err := packet.SerializeMarker(&ciphertext); err != nil {
		t.Fatal(err)
	}
	writer, err := openpgp.EncryptWithParams(&ciphertext, nil, keys, nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := writer.Write([]byte("hidden recipient message")); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	root := t.TempDir()
	req := request{Input: filepath.Join(root, "message.pgp"), Output: filepath.Join(root, "plaintext")}
	if err := os.WriteFile(req.Input, ciphertext.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	report, err := inspectFile(req, keys)
	if err != nil {
		t.Fatal(err)
	}
	if !report.HasEncryptedData || report.InvalidData || report.MissingSecretKey || report.NeedsPassphrase || report.HasPlaintext {
		t.Fatalf("unexpected inspection report: %+v", report)
	}
	if len(report.RecipientIDs) != 1 || report.RecipientIDs[0] != keyID(0) {
		t.Fatalf("unexpected recipients: %v", report.RecipientIDs)
	}
	if _, err := os.Stat(req.Output); !os.IsNotExist(err) {
		t.Fatalf("inspection should leave no output, got stat error %v", err)
	}
}

func TestDecryptLegacySHA1Signature(t *testing.T) {
	key, err := openpgp.NewEntity("Test Key", "", "test@example.test", &packet.Config{Algorithm: packet.PubKeyAlgoEdDSA})
	if err != nil {
		t.Fatal(err)
	}
	keys := openpgp.EntityList{key}
	message := []byte("legacy signed message")
	signature := &packet.Signature{
		SigType:      packet.SigTypeBinary,
		PubKeyAlgo:   key.PrimaryKey.PubKeyAlgo,
		Hash:         crypto.SHA1,
		CreationTime: time.Now(),
		IssuerKeyId:  &key.PrimaryKey.KeyId,
	}
	hash := signature.Hash.New()
	hash.Write(message)
	// Legacy SHA-1 signatures predate the library's randomization notation.
	randomize := false
	if err := signature.Sign(hash, key.PrivateKey, &packet.Config{NonDeterministicSignaturesViaNotation: &randomize}); err != nil {
		t.Fatal(err)
	}
	var signed bytes.Buffer
	if err := signature.Serialize(&signed); err != nil {
		t.Fatal(err)
	}
	for _, test := range []struct {
		name            string
		plaintext       []byte
		tamperCipher    bool
		wantSignature   string
		wantIntegrity   bool
		wantPublishable bool
	}{
		{"valid legacy signature", message, false, "validSHA1", false, true},
		{"signature over different data", []byte("different message"), false, "invalid", false, false},
		{"damaged ciphertext", message, true, "", true, false},
	} {
		t.Run(test.name, func(t *testing.T) {
			var ciphertext bytes.Buffer
			writer, err := openpgp.EncryptWithParams(&ciphertext, keys, nil, &openpgp.EncryptParams{OutsideSig: signed.Bytes()})
			if err != nil {
				t.Fatal(err)
			}
			if _, err := writer.Write(test.plaintext); err != nil {
				t.Fatal(err)
			}
			if err := writer.Close(); err != nil {
				t.Fatal(err)
			}
			data := ciphertext.Bytes()
			if test.tamperCipher {
				data[len(data)-1] ^= 1
			}
			root := t.TempDir()
			input, output := filepath.Join(root, "message.pgp"), filepath.Join(root, "plaintext")
			if err := os.WriteFile(input, data, 0600); err != nil {
				t.Fatal(err)
			}
			report, err := decrypt(request{Input: input, Output: output}, keys)
			if err != nil {
				t.Fatal(err)
			}
			if report.HasPlaintext != test.wantPublishable || report.IntegrityFailed != test.wantIntegrity {
				t.Fatalf("unexpected decryption report: %+v", report)
			}
			if test.wantSignature != "" && (len(report.Signatures) != 1 || report.Signatures[0].Status != test.wantSignature) {
				t.Fatalf("unexpected signatures: %+v", report.Signatures)
			}
			if test.wantPublishable {
				actual, err := os.ReadFile(output)
				if err != nil || !bytes.Equal(actual, test.plaintext) {
					t.Fatalf("wrong decrypted file: %q (%v)", actual, err)
				}
			}
		})
	}
}

func TestDetachedSignatureVerifiesWithExportedPublicKey(t *testing.T) {
	root := t.TempDir()
	password := "signing test passphrase"
	entity, err := generateKey(request{Name: "Test Key", Email: "test@example.test", Password: password})
	if err != nil {
		t.Fatal(err)
	}
	id := fingerprint(entity.PrimaryKey)
	publicKey := filepath.Join(root, "public.asc")
	if err := exportKey(request{Output: publicKey}, entity); err != nil {
		t.Fatal(err)
	}
	verificationKeys, err := readImport(publicKey)
	if err != nil {
		t.Fatal(err)
	}
	message := []byte("OneClick OpenPGP test message")
	source := filepath.Join(root, "message.txt")
	if err := os.WriteFile(source, message, 0600); err != nil {
		t.Fatal(err)
	}
	signature := filepath.Join(root, "message.sig.asc")
	if err := protect(request{
		Files: []string{source}, Armor: true, Output: signature, SigningKey: id, SigningPassphrase: password,
	}, openpgp.EntityList{entity}); err != nil {
		t.Fatal(err)
	}
	signed, err := os.ReadFile(signature)
	if err != nil {
		t.Fatal(err)
	}
	_, signer, err := openpgp.VerifyArmoredDetachedSignature(verificationKeys, bytes.NewReader(message), bytes.NewReader(signed), nil)
	if err != nil {
		t.Fatal(err)
	}
	if fingerprint(signer.PrimaryKey) != id {
		t.Fatal("signature has the wrong signer")
	}
	message[0] ^= 1
	if _, _, err := openpgp.VerifyArmoredDetachedSignature(verificationKeys, bytes.NewReader(message), bytes.NewReader(signed), nil); err == nil {
		t.Fatal("modified message passed verification")
	}
}

func TestKeyringRetainsRevocationAndPrivateKeyAcrossPublicImports(t *testing.T) {
	root := t.TempDir()
	password := "keyring test passphrase"
	entity, err := generateKey(request{Name: "Test Key", Email: "test@example.test", Password: password})
	if err != nil {
		t.Fatal(err)
	}
	original := filepath.Join(root, "original.asc")
	if err := exportKey(request{Output: original}, entity); err != nil {
		t.Fatal(err)
	}
	home := filepath.Join(root, "keyring")
	if err := updateKeys(home, entity); err != nil {
		t.Fatal(err)
	}
	if err := entity.DecryptPrivateKeys([]byte(password)); err != nil {
		t.Fatal(err)
	}
	if err := entity.Revoke(packet.KeyCompromised, "", nil); err != nil {
		t.Fatal(err)
	}
	revoked := filepath.Join(root, "revoked.asc")
	if err := exportKey(request{Output: revoked}, entity); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{revoked, original, revoked} {
		updated, err := readImport(path)
		if err != nil {
			t.Fatal(err)
		}
		if err := updateKeys(home, updated...); err != nil {
			t.Fatal(err)
		}
	}
	keys, err := loadKeys(home)
	if err != nil {
		t.Fatal(err)
	}
	if len(keys) != 1 || len(keys[0].Revocations) != 1 || !keys[0].PrivateKey.Encrypted {
		t.Fatal("keyring lost its private key or duplicated a revocation")
	}
	info := describeKeys(keys)[0]
	if info.Validity != "revoked" || info.CanEncrypt || info.CanSign {
		t.Fatal("revoked key remains usable")
	}
}
