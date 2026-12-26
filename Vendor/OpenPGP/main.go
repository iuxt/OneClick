// cat-pgp is an app-bundled OpenPGP engine. Requests and responses are
// JSON on stdin/stdout; file contents stream directly between files and OpenPGP.
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
)

type request struct {
	Operation         string
	Home              string
	Input             string
	Signature         string
	Output            string
	Files             []string
	FileName          string
	Armor             bool
	CompressZIP       bool
	Recipients        []string
	SigningKey        string
	SigningPassphrase string
	Password          string
	Fingerprint       string
	Name              string
	Email             string
	Years             int
}

type response struct {
	Error       string            `json:"error,omitempty"`
	Code        string            `json:"code,omitempty"`
	Fingerprint string            `json:"fingerprint,omitempty"`
	Keys        []keyInfo         `json:"keys,omitempty"`
	Report      *decryptionReport `json:"report,omitempty"`
}

var errSigningPassphrase = errors.New("a signing key passphrase is required")
var errKeyNotFound = errors.New("the key is no longer in the keyring")
var errZIPCompressionUnsupported = errors.New("OpenPGP ZIP compression requires every selected recipient key to advertise ZIP support")

func main() {
	// The app reports process failure separately from operation errors. Avoid
	// including file contents, request JSON or secrets in the error response.
	out := response{}
	var req request
	if err := json.NewDecoder(os.Stdin).Decode(&req); err != nil {
		out.Error = "Invalid OpenPGP request."
	} else if err := perform(req, &out); err != nil {
		out.Error = err.Error()
		switch {
		case errors.Is(err, errSigningPassphrase):
			out.Code = "signingPassphraseRequired"
		case errors.Is(err, errKeyNotFound):
			out.Code = "keyNotFound"
		case errors.Is(err, errZIPCompressionUnsupported):
			out.Code = "zipCompressionUnsupported"
		}
	}
	if err := json.NewEncoder(os.Stdout).Encode(out); err != nil {
		os.Exit(1)
	}
}

func perform(req request, out *response) error {
	switch req.Operation {
	case "generate":
		entity, err := generateKey(req)
		if err != nil {
			return err
		}
		if err := updateKeys(req.Home, entity); err != nil {
			return err
		}
		out.Fingerprint = fingerprint(entity.PrimaryKey)
		return nil
	case "import":
		keys, err := readImport(req.Input)
		if err != nil {
			return err
		}
		return updateKeys(req.Home, keys...)
	case "delete":
		return deleteKey(req.Home, req.Fingerprint)
	case "list", "export", "protect", "inspect", "decrypt", "verify":
		keys, err := loadKeys(req.Home)
		if err != nil {
			return err
		}
		switch req.Operation {
		case "list":
			out.Keys = describeKeys(keys)
		case "export":
			return exportKey(req, findKey(keys, req.Fingerprint))
		case "protect":
			return protect(req, keys)
		case "inspect":
			out.Report, err = inspectFile(req, keys)
			return err
		case "verify":
			out.Report, err = verifyDetached(req, keys)
			return err
		case "decrypt":
			out.Report, err = decrypt(req, keys)
			return err
		}
		return nil
	default:
		return fmt.Errorf("unknown OpenPGP operation")
	}
}

func createOutput(path string) (*os.File, error) {
	return os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
}
