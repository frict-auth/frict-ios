// Command ios-e2e is the e2e harness's server side. scripts/e2e.sh copies it
// into a frict-server source tree, because it imports that module's internal
// packages.
//
//	ios-e2e tls DIR LISTEN BACKEND   writes DIR/ca.pem, serves TLS for localhost on LISTEN, proxies to BACKEND
//	ios-e2e enroll SERVER HOST IKEY SKEY_FILE USERNAME   prints the activation link from /auth/v2/enroll
//	ios-e2e status SERVER HOST IKEY SKEY_FILE LINK      prints enroll_status for the link's user
package main

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/frict-auth/frict-server/internal/duosig"
)

func main() {
	if len(os.Args) < 2 {
		log.Fatal("usage: ios-e2e tls|enroll|status ...")
	}
	switch args := os.Args[2:]; os.Args[1] {
	case "tls":
		need(args, 3)
		serveTLS(args[0], args[1], args[2])
	case "enroll":
		need(args, 5)
		var out struct {
			Response struct {
				ActivationCode string `json:"activation_code"`
			} `json:"response"`
		}
		duo(args, "/auth/v2/enroll", map[string]string{"username": args[4]}, &out)
		fmt.Println(out.Response.ActivationCode)
	case "status":
		need(args, 5)
		link, err := url.Parse(args[4])
		check(err)
		var out struct {
			Response string `json:"response"`
		}
		duo(args, "/auth/v2/enroll_status",
			map[string]string{"user_id": link.Query().Get("user_id"), "activation_code": args[4]}, &out)
		fmt.Println(out.Response)
	default:
		log.Fatalf("unknown command %q", os.Args[1])
	}
}

func need(args []string, n int) {
	if len(args) != n {
		log.Fatalf("%s needs %d arguments, got %d", os.Args[1], n, len(args))
	}
}

// duo makes a Duo Auth API call signed as Authentik's Duo stage signs it.
// args are SERVER HOST IKEY SKEY_FILE.
func duo(args []string, path string, params map[string]string, out any) {
	skey, err := os.ReadFile(args[3])
	check(err)
	body, err := json.Marshal(params)
	check(err)
	req, err := http.NewRequest(http.MethodPost, args[0]+path, bytes.NewReader(body))
	check(err)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Date", time.Now().UTC().Format(time.RFC1123Z))
	check(duosig.Sign(req, body, args[2], strings.TrimSpace(string(skey)), args[1]))
	resp, err := http.DefaultClient.Do(req)
	check(err)
	defer resp.Body.Close()
	raw, err := io.ReadAll(resp.Body)
	check(err)
	if resp.StatusCode != http.StatusOK {
		log.Fatalf("%s: %d %s", path, resp.StatusCode, raw)
	}
	check(json.Unmarshal(raw, out))
}

// serveTLS terminates TLS for localhost with a fresh CA, as a reverse proxy
// does in production.
func serveTLS(dir, listen, backend string) {
	caKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	check(err)
	now := time.Now()
	caTmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: "frict-ios e2e CA"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.Add(24 * time.Hour),
		IsCA:                  true,
		BasicConstraintsValid: true,
		KeyUsage:              x509.KeyUsageCertSign,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, caTmpl, caTmpl, &caKey.PublicKey, caKey)
	check(err)
	ca, err := x509.ParseCertificate(caDER)
	check(err)
	leafKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	check(err)
	leafDER, err := x509.CreateCertificate(rand.Reader, &x509.Certificate{
		SerialNumber: big.NewInt(2),
		Subject:      pkix.Name{CommonName: "localhost"},
		DNSNames:     []string{"localhost"},
		IPAddresses:  []net.IP{net.IPv4(127, 0, 0, 1)},
		NotBefore:    now.Add(-time.Hour),
		NotAfter:     now.Add(24 * time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}, ca, &leafKey.PublicKey, caKey)
	check(err)
	check(os.WriteFile(filepath.Join(dir, "ca.pem"),
		pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: caDER}), 0o644))

	target, err := url.Parse(backend)
	check(err)
	srv := &http.Server{
		Addr:    listen,
		Handler: httputil.NewSingleHostReverseProxy(target),
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{{
			Certificate: [][]byte{leafDER, caDER},
			PrivateKey:  leafKey,
		}}},
	}
	log.Fatal(srv.ListenAndServeTLS("", ""))
}

func check(err error) {
	if err != nil {
		log.Fatal(err)
	}
}
