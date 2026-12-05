// Command app-attest-vectors prints App Attest enrollment test vectors made
// by frict-server's own code, and a test CA for the simulator's attester
// whose root frict-server's appattest.Verifier trusts in the e2e check.
// scripts/gen-vectors.sh copies it into a frict-server source tree, because
// it imports that module's packages.
package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/json"
	"log"
	"math/big"
	"os"
	"time"

	"github.com/frict-auth/frict-server/internal/fakephone"
)

func main() {
	rootKey, root := newCA("frict-ios test App Attest root", nil, nil)
	interKey, inter := newCA("frict-ios test App Attest intermediate", root, rootKey)
	pool := x509.NewCertPool()
	pool.AddCert(root)
	_, err := inter.Verify(x509.VerifyOptions{Roots: pool, KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny}})
	check(err)
	interPKCS8, err := x509.MarshalPKCS8PrivateKey(interKey)
	check(err)

	const userID, code = "DUABCDEFGHIJKLMNOPQRSTUVWXYZ", "Q2LSKBNV3UOBH7GZ4TCQXE6OUA"
	deviceKey, approvalKey := spki(), spki()
	appAttestKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	check(err)
	point, err := appAttestKey.PublicKey.ECDH()
	check(err)
	keyID := sha256.Sum256(point.Bytes())
	clientData := fakephone.AppAttestClientData(userID, code, deviceKey, approvalKey)
	attestHash := sha256.Sum256([]byte(code))
	assertHash := sha256.Sum256(clientData)

	std := base64.StdEncoding.EncodeToString
	enc := json.NewEncoder(os.Stdout)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	check(enc.Encode(map[string]any{
		"frict_server_commit": os.Args[1],
		"app_id":              fakephone.IOSAppID,
		"ca": map[string]string{
			"root":                   std(root.Raw),
			"intermediate":           std(inter.Raw),
			"intermediate_subject":   std(inter.RawSubject),
			"intermediate_key_pkcs8": std(interPKCS8),
		},
		"user_id":                 userID,
		"activation_code":         code,
		"device_key":              deviceKey,
		"approval_key":            approvalKey,
		"key_id_base64":           std(keyID[:]),
		"key_id":                  base64.RawURLEncoding.EncodeToString(keyID[:]),
		"client_data":             std(clientData),
		"attest_client_data_hash": std(attestHash[:]),
		"assert_client_data_hash": std(assertHash[:]),
	}))
}

// newCA makes a CA certificate as fakephone.NewCA does, signed by parent
// (self-signed when nil).
func newCA(cn string, parent *x509.Certificate, parentKey *ecdsa.PrivateKey) (*ecdsa.PrivateKey, *x509.Certificate) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	check(err)
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 127))
	check(err)
	tmpl := &x509.Certificate{
		SerialNumber:          serial,
		Subject:               pkix.Name{CommonName: cn},
		NotBefore:             time.Date(2020, 1, 1, 0, 0, 0, 0, time.UTC),
		NotAfter:              time.Date(2045, 1, 1, 0, 0, 0, 0, time.UTC),
		IsCA:                  true,
		BasicConstraintsValid: true,
		KeyUsage:              x509.KeyUsageCertSign,
	}
	if parent == nil {
		parent, parentKey = tmpl, key
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, parent, &key.PublicKey, parentKey)
	check(err)
	cert, err := x509.ParseCertificate(der)
	check(err)
	return key, cert
}

// spki is a new P-256 public key as the enroll body carries it.
func spki() string {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	check(err)
	der, err := x509.MarshalPKIXPublicKey(&key.PublicKey)
	check(err)
	return base64.RawURLEncoding.EncodeToString(der)
}

func check(err error) {
	if err != nil {
		log.Fatal(err)
	}
}
