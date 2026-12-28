package core

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"errors"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func newTLSServerForHost(t *testing.T, host string, handler http.Handler) (*httptest.Server, *x509.CertPool) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: host},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		BasicConstraintsValid: true,
		DNSNames:              []string{host},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	pool := x509.NewCertPool()
	pool.AddCert(cert)
	server := httptest.NewUnstartedServer(handler)
	server.TLS = &tls.Config{
		Certificates: []tls.Certificate{{
			Certificate: [][]byte{der},
			PrivateKey:  key,
		}},
	}
	server.StartTLS()
	t.Cleanup(server.Close)
	return server, pool
}

func seedResolverCache(resolver *dnsResolver, host, subnet string, addresses ...string) {
	resolver.mu.Lock()
	resolver.cache[host+"|"+subnet] = dnsCacheEntry{
		addresses: addresses,
		expires:   time.Now().Add(time.Minute),
	}
	resolver.mu.Unlock()
}

func TestCDNTransportFallbackHandlesAllDNSErrorsAndReplaysPOSTBody(t *testing.T) {
	const targetHost = "log.snssdk.com"
	const payload = `{"magic_tag":"ss_app_log"}`
	const goodIP = "117.33.188.99"

	cases := []struct {
		name string
		err  error
	}{
		{
			name: "windows_nodata_wsano_data",
			err:  &net.DNSError{Err: "getaddrinfow: The requested name is valid, but no data of the requested type was found", Name: targetHost},
		},
		{
			name: "nxdomain",
			err:  &net.DNSError{Err: "no such host", Name: targetHost, IsNotFound: true},
		},
		{
			name: "dns_timeout",
			err:  &net.DNSError{Err: "i/o timeout", Name: targetHost, IsTimeout: true},
		},
		{
			name: "dns_temporary_servfail",
			err:  &net.DNSError{Err: "server misbehaving", Name: targetHost, IsTemporary: true},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var receivedHost, receivedBody, receivedSNI string
			server, pool := newTLSServerForHost(t, targetHost, http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				body, _ := io.ReadAll(request.Body)
				receivedHost = request.Host
				receivedBody = string(body)
				if request.TLS != nil {
					receivedSNI = request.TLS.ServerName
				}
				_, _ = writer.Write([]byte(`{"device_id_str":"123456"}`))
			}))
			_, serverPort, _ := net.SplitHostPort(server.Listener.Addr().String())

			base := newCoreTransport(nil, false)
			base.TLSClientConfig.RootCAs = pool
			base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
				host, _, _ := net.SplitHostPort(address)
				if host == targetHost {
					return nil, tc.err
				}
				if host == goodIP {
					return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
				}
				return nil, errors.New("unexpected dial target: " + address)
			}

			resolver := newDNSResolver(base)
			resolver.endpoints = nil
			seedResolverCache(resolver, targetHost, "", goodIP)
			cdn := newCDNTransport(base, resolver)

			request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+net.JoinHostPort(targetHost, serverPort)+"/service/2/device_register/", bytes.NewReader([]byte(payload)))
			if err != nil {
				t.Fatal(err)
			}
			response, err := cdn.RoundTrip(request)
			if err != nil {
				t.Fatalf("RoundTrip failed: %v", err)
			}
			defer response.Body.Close()
			body, err := io.ReadAll(response.Body)
			if err != nil {
				t.Fatal(err)
			}
			if string(body) != `{"device_id_str":"123456"}` {
				t.Fatalf("response body = %q", string(body))
			}
			if receivedBody != payload {
				t.Fatalf("received POST body = %q, want %q", receivedBody, payload)
			}
			if receivedSNI != targetHost {
				t.Fatalf("received SNI = %q, want %q", receivedSNI, targetHost)
			}
			if !strings.HasPrefix(receivedHost, targetHost) {
				t.Fatalf("received Host = %q, want prefix %q", receivedHost, targetHost)
			}
		})
	}
}

func TestCDNTransportFallbackHandlesHijackedDialAndSkipsFailedIP(t *testing.T) {
	const targetHost = "log.snssdk.com"
	const hijackedIP = "1.2.3.4"
	const goodIP = "117.33.188.99"

	t.Run("fallback_to_different_ip_after_dial_failure", func(t *testing.T) {
		server, pool := newTLSServerForHost(t, targetHost, http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
			_, _ = writer.Write([]byte("ok"))
		}))
		_, serverPort, _ := net.SplitHostPort(server.Listener.Addr().String())

		var dialedHijacked atomic.Int32
		base := newCoreTransport(nil, false)
		base.TLSClientConfig.RootCAs = pool
		base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
			host, _, _ := net.SplitHostPort(address)
			switch host {
			case targetHost:
				dialedHijacked.Add(1)
				return nil, &net.OpError{
					Op:   "dial",
					Net:  "tcp",
					Addr: &net.TCPAddr{IP: net.ParseIP(hijackedIP), Port: 443},
					Err:  errors.New("connectex: connection refused"),
				}
			case hijackedIP:
				dialedHijacked.Add(1)
				return nil, errors.New("should skip already-failed ip")
			case goodIP:
				return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
			default:
				return nil, errors.New("unexpected dial target: " + address)
			}
		}

		resolver := newDNSResolver(base)
		resolver.endpoints = nil
		seedResolverCache(resolver, targetHost, "", hijackedIP, goodIP)
		cdn := newCDNTransport(base, resolver)

		request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+net.JoinHostPort(targetHost, serverPort)+"/register", bytes.NewReader([]byte("{}")))
		if err != nil {
			t.Fatal(err)
		}
		response, err := cdn.RoundTrip(request)
		if err != nil {
			t.Fatalf("RoundTrip failed: %v", err)
		}
		response.Body.Close()
		if got := dialedHijacked.Load(); got != 1 {
			t.Fatalf("hijacked IP dialed %d times, want 1", got)
		}
	})

	t.Run("skip_redial_when_doh_returns_same_failed_ip", func(t *testing.T) {
		var dialCount atomic.Int32
		base := newCoreTransport(nil, false)
		base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
			dialCount.Add(1)
			return nil, &net.OpError{
				Op:   "dial",
				Net:  "tcp",
				Addr: &net.TCPAddr{IP: net.ParseIP(hijackedIP), Port: 443},
				Err:  errors.New("connectex: connection refused"),
			}
		}

		resolver := newDNSResolver(base)
		resolver.endpoints = nil
		seedResolverCache(resolver, targetHost, "", hijackedIP)
		seedResolverCache(resolver, targetHost, dnsAlternateSubnet, hijackedIP)
		cdn := newCDNTransport(base, resolver)

		request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+targetHost+"/register", bytes.NewReader([]byte("{}")))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := cdn.RoundTrip(request); err == nil {
			t.Fatal("expected dial error")
		} else if !strings.Contains(err.Error(), "没有查到可再尝试的地址") {
			t.Fatalf("unexpected error = %v", err)
		}
		if got := dialCount.Load(); got != 1 {
			t.Fatalf("dial count = %d, want 1", got)
		}
	})
}

func TestCDNTransportFallbackHandlesTLSHandshakeFailures(t *testing.T) {
	const targetHost = "log.snssdk.com"
	const goodIP = "117.33.188.99"

	goodServer, goodPool := newTLSServerForHost(t, targetHost, http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		body, _ := io.ReadAll(request.Body)
		_, _ = writer.Write(body)
	}))
	_, goodPort, _ := net.SplitHostPort(goodServer.Listener.Addr().String())

	wrongCertServer, _ := newTLSServerForHost(t, "wrong.example", http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = writer.Write([]byte("wrong"))
	}))

	plainHTTPServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = writer.Write([]byte("plain"))
	}))
	defer plainHTTPServer.Close()

	eofListener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer eofListener.Close()
	go func() {
		for {
			conn, acceptErr := eofListener.Accept()
			if acceptErr != nil {
				return
			}
			_ = conn.Close()
		}
	}()

	hangListener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer hangListener.Close()
	go func() {
		for {
			conn, acceptErr := hangListener.Accept()
			if acceptErr != nil {
				return
			}
			t.Cleanup(func() { _ = conn.Close() })
		}
	}()

	cases := []struct {
		name       string
		hijackAddr string
		tlsTimeout time.Duration
	}{
		{name: "wrong_certificate", hijackAddr: wrongCertServer.Listener.Addr().String()},
		{name: "non_tls_record_header", hijackAddr: plainHTTPServer.Listener.Addr().String()},
		{name: "handshake_eof_reset", hijackAddr: eofListener.Addr().String()},
		{name: "handshake_timeout", hijackAddr: hangListener.Addr().String(), tlsTimeout: 80 * time.Millisecond},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			base := newCoreTransport(nil, false)
			base.TLSClientConfig.RootCAs = goodPool
			if tc.tlsTimeout > 0 {
				base.TLSHandshakeTimeout = tc.tlsTimeout
			}
			base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
				host, _, _ := net.SplitHostPort(address)
				if host == targetHost {
					return (&net.Dialer{}).DialContext(ctx, network, tc.hijackAddr)
				}
				if host == goodIP {
					return (&net.Dialer{}).DialContext(ctx, network, goodServer.Listener.Addr().String())
				}
				return nil, errors.New("unexpected dial target: " + address)
			}

			resolver := newDNSResolver(base)
			resolver.endpoints = nil
			seedResolverCache(resolver, targetHost, "", goodIP)
			cdn := newCDNTransport(base, resolver)

			request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+net.JoinHostPort(targetHost, goodPort)+"/register", bytes.NewReader([]byte("hello-tls")))
			if err != nil {
				t.Fatal(err)
			}
			response, err := cdn.RoundTrip(request)
			if err != nil {
				t.Fatalf("RoundTrip failed: %v", err)
			}
			defer response.Body.Close()
			body, err := io.ReadAll(response.Body)
			if err != nil {
				t.Fatal(err)
			}
			if string(body) != "hello-tls" {
				t.Fatalf("body = %q, want %q", string(body), "hello-tls")
			}
		})
	}
}

func TestCDNTransportFallbackDoesNotReplayPOSTAfterGotConn(t *testing.T) {
	const targetHost = "log.snssdk.com"
	const goodIP = "117.33.188.99"

	var hits atomic.Int32
	server, pool := newTLSServerForHost(t, targetHost, http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		hits.Add(1)
		hijacker, ok := writer.(http.Hijacker)
		if !ok {
			http.Error(writer, "no hijack", http.StatusInternalServerError)
			return
		}
		conn, _, err := hijacker.Hijack()
		if err == nil {
			_ = conn.Close()
		}
	}))
	_, serverPort, _ := net.SplitHostPort(server.Listener.Addr().String())

	var dohDialed atomic.Int32
	base := newCoreTransport(nil, false)
	base.TLSClientConfig.RootCAs = pool
	base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		host, _, _ := net.SplitHostPort(address)
		if host == targetHost {
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}
		if host == goodIP {
			dohDialed.Add(1)
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}
		return nil, errors.New("unexpected dial target: " + address)
	}

	resolver := newDNSResolver(base)
	resolver.endpoints = nil
	seedResolverCache(resolver, targetHost, "", goodIP)
	cdn := newCDNTransport(base, resolver)

	request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+net.JoinHostPort(targetHost, serverPort)+"/register", bytes.NewReader([]byte("once")))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := cdn.RoundTrip(request); err == nil {
		t.Fatal("expected EOF after hijack")
	}
	if got := hits.Load(); got != 1 {
		t.Fatalf("server POST hits = %d, want 1", got)
	}
	if got := dohDialed.Load(); got != 0 {
		t.Fatalf("DoH fallback unexpectedly dialed %d times after GotConn", got)
	}
}

func TestCDNTransportFallbackSkipsDoHWhenProxyConfigured(t *testing.T) {
	const targetHost = "log.snssdk.com"
	const goodIP = "117.33.188.99"

	t.Run("static_proxy_configured", func(t *testing.T) {
		var dohDialed atomic.Int32
		proxyURL, _ := url.Parse("http://127.0.0.1:1")
		base := newCoreTransport(http.ProxyURL(proxyURL), false)
		base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
			host, _, _ := net.SplitHostPort(address)
			if host == goodIP {
				dohDialed.Add(1)
			}
			return nil, &net.DNSError{Err: "proxy dns failed", Name: host}
		}

		resolver := newDNSResolver(base)
		resolver.endpoints = nil
		seedResolverCache(resolver, targetHost, "", goodIP)
		cdn := newCDNTransport(base, resolver)

		request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+targetHost+"/register", bytes.NewReader([]byte("{}")))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := cdn.RoundTrip(request); err == nil {
			t.Fatal("expected error with broken proxy")
		}
		if got := dohDialed.Load(); got != 0 {
			t.Fatalf("DoH fallback dialed %d times despite proxy configured", got)
		}
	})

	t.Run("proxy_resolver_error", func(t *testing.T) {
		var dohDialed atomic.Int32
		base := newCoreTransport(func(*http.Request) (*url.URL, error) {
			return nil, errors.New("pac failed")
		}, false)
		base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
			dohDialed.Add(1)
			return nil, errors.New("should not dial")
		}

		resolver := newDNSResolver(base)
		resolver.endpoints = nil
		seedResolverCache(resolver, targetHost, "", goodIP)
		cdn := newCDNTransport(base, resolver)

		request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+targetHost+"/register", bytes.NewReader([]byte("{}")))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := cdn.RoundTrip(request); err == nil {
			t.Fatal("expected proxy error")
		}
		if got := dohDialed.Load(); got != 0 {
			t.Fatalf("DoH fallback dialed %d times despite proxy error", got)
		}
	})
}

func TestCDNTransportFallbackTriesAlternateSubnetWhenPrimaryFails(t *testing.T) {
	const targetHost = "log.snssdk.com"
	const badPrimaryIP = "117.33.188.1"
	const goodAlternateIP = "117.33.188.99"

	server, pool := newTLSServerForHost(t, targetHost, http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = writer.Write([]byte("alternate-ok"))
	}))
	_, serverPort, _ := net.SplitHostPort(server.Listener.Addr().String())

	base := newCoreTransport(nil, false)
	base.TLSClientConfig.RootCAs = pool
	base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		host, _, _ := net.SplitHostPort(address)
		switch host {
		case targetHost:
			return nil, &net.DNSError{Err: "getaddrinfow: nodata", Name: targetHost}
		case badPrimaryIP:
			return nil, &net.OpError{Op: "dial", Net: "tcp", Addr: &net.TCPAddr{IP: net.ParseIP(badPrimaryIP), Port: 443}, Err: errors.New("refused")}
		case goodAlternateIP:
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		default:
			return nil, errors.New("unexpected dial target: " + address)
		}
	}

	resolver := newDNSResolver(base)
	resolver.endpoints = nil
	seedResolverCache(resolver, targetHost, "", badPrimaryIP)
	seedResolverCache(resolver, targetHost, dnsAlternateSubnet, goodAlternateIP)
	cdn := newCDNTransport(base, resolver)

	request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+net.JoinHostPort(targetHost, serverPort)+"/register", bytes.NewReader([]byte("{}")))
	if err != nil {
		t.Fatal(err)
	}
	response, err := cdn.RoundTrip(request)
	if err != nil {
		t.Fatalf("RoundTrip failed: %v", err)
	}
	defer response.Body.Close()
	body, _ := io.ReadAll(response.Body)
	if string(body) != "alternate-ok" {
		t.Fatalf("body = %q, want %q", string(body), "alternate-ok")
	}
}

func TestCDNTransportFallbackSkipsIneligibleRequests(t *testing.T) {
	const goodIP = "117.33.188.99"

	cases := []struct {
		name    string
		request func() *http.Request
	}{
		{
			name: "non_replayable_cover_body",
			request: func() *http.Request {
				ctx := context.WithValue(context.Background(), nativeCoverNetworkKey{}, true)
				req, _ := http.NewRequestWithContext(ctx, http.MethodGet, "https://log.snssdk.com/cover", io.NopCloser(strings.NewReader("stream")))
				return req
			},
		},
		{
			name: "non_replayable_body",
			request: func() *http.Request {
				req, _ := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://log.snssdk.com/register", io.NopCloser(strings.NewReader("stream")))
				req.GetBody = nil
				return req
			},
		},
		{
			name: "localhost",
			request: func() *http.Request {
				req, _ := http.NewRequestWithContext(context.Background(), http.MethodGet, "https://localhost/test", nil)
				return req
			},
		},
		{
			name: "ip_literal",
			request: func() *http.Request {
				req, _ := http.NewRequestWithContext(context.Background(), http.MethodGet, "https://1.2.3.4/test", nil)
				return req
			},
		},
		{
			name: "single_label_host",
			request: func() *http.Request {
				req, _ := http.NewRequestWithContext(context.Background(), http.MethodGet, "http://nas/api", nil)
				return req
			},
		},
		{
			name: "canceled_context",
			request: func() *http.Request {
				ctx, cancel := context.WithCancel(context.Background())
				cancel()
				req, _ := http.NewRequestWithContext(ctx, http.MethodGet, "https://log.snssdk.com/test", nil)
				return req
			},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var dohDialed atomic.Int32
			base := newCoreTransport(nil, false)
			base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
				host, _, _ := net.SplitHostPort(address)
				if host == goodIP {
					dohDialed.Add(1)
				}
				return nil, &net.DNSError{Err: "lookup failed", Name: host}
			}

			resolver := newDNSResolver(base)
			resolver.endpoints = nil
			seedResolverCache(resolver, "log.snssdk.com", "", goodIP)
			seedResolverCache(resolver, "localhost", "", goodIP)
			seedResolverCache(resolver, "nas", "", goodIP)
			cdn := newCDNTransport(base, resolver)

			if _, err := cdn.RoundTrip(tc.request()); err == nil {
				t.Fatal("expected error")
			}
			if got := dohDialed.Load(); got != 0 {
				t.Fatalf("DoH fallback unexpectedly dialed %d times", got)
			}
		})
	}
}

func TestDNSResolverIncludesIPFallbackEndpointsAndRecoversFromSystemDNSFailure(t *testing.T) {
	resolver := newDNSResolver(newCoreTransport(nil, false))
	wantEndpoints := []string{
		"https://dns.alidns.com/resolve",
		"https://223.5.5.5/resolve",
		"https://dns.google/resolve",
		"https://8.8.8.8/resolve",
	}
	if len(resolver.endpoints) != len(wantEndpoints) {
		t.Fatalf("endpoints = %v, want %v", resolver.endpoints, wantEndpoints)
	}
	for i, want := range wantEndpoints {
		if resolver.endpoints[i] != want {
			t.Fatalf("endpoints[%d] = %q, want %q", i, resolver.endpoints[i], want)
		}
	}

	dohServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		writer.Header().Set("Content-Type", "application/dns-json")
		_, _ = writer.Write([]byte(`{"Status":0,"Answer":[{"type":1,"TTL":60,"data":"117.33.188.99"}]}`))
	}))
	defer dohServer.Close()

	base := newCoreTransport(nil, false)
	base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		host, _, _ := net.SplitHostPort(address)
		if host == "dns.alidns.com" {
			return nil, &net.DNSError{Err: "system dns down", Name: host, IsTimeout: true}
		}
		return (&net.Dialer{}).DialContext(ctx, network, address)
	}
	testResolver := newDNSResolver(base)
	testResolver.endpoints = []string{
		"https://dns.alidns.com/resolve",
		dohServer.URL + "/resolve",
	}

	entry, _, err := testResolver.lookup(context.Background(), "log.snssdk.com", "", "A", testResolver.generation.Load())
	if err != nil {
		t.Fatalf("lookupEntry failed: %v", err)
	}
	if len(entry.addresses) != 1 || entry.addresses[0] != "117.33.188.99" {
		t.Fatalf("addresses = %v, want [117.33.188.99]", entry.addresses)
	}
}

func TestCDNTransportResolvedAttemptsBudgetIgnoresPreTriedIPs(t *testing.T) {
	const targetHost = "log.snssdk.com"
	const goodIP = "117.33.188.99"

	server, pool := newTLSServerForHost(t, targetHost, http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = writer.Write([]byte("budget-ok"))
	}))
	_, serverPort, _ := net.SplitHostPort(server.Listener.Addr().String())

	base := newCoreTransport(nil, false)
	base.TLSClientConfig.RootCAs = pool
	base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		host, _, _ := net.SplitHostPort(address)
		if host == goodIP {
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}
		return nil, errors.New("unexpected dial target: " + address)
	}

	resolver := newDNSResolver(base)
	resolver.endpoints = nil
	seedResolverCache(resolver, targetHost, "", "1.1.1.1", goodIP)
	cdn := newCDNTransport(base, resolver)

	preTried := map[string]bool{
		"1.1.1.1": true,
		"1.1.1.2": true,
		"1.1.1.3": true,
		"1.1.1.4": true,
	}
	request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+net.JoinHostPort(targetHost, serverPort)+"/register", bytes.NewReader([]byte("{}")))
	if err != nil {
		t.Fatal(err)
	}
	response, err := cdn.roundTripResolved(request, nil, request.URL.Host, []string{"", dnsAlternateSubnet}, preTried, errors.New("initial failed"), cdn.resolver.generation.Load())
	if err != nil {
		t.Fatalf("roundTripResolved failed: %v", err)
	}
	defer response.Body.Close()
	body, _ := io.ReadAll(response.Body)
	if string(body) != "budget-ok" {
		t.Fatalf("body = %q, want %q", string(body), "budget-ok")
	}
}

func TestCDNTransportHostnameRetryKeepsProxy(t *testing.T) {
	const host = "media.example.test"
	const ip = "192.0.2.4"
	targets := make(chan string, 4)
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodConnect {
			t.Errorf("expected CONNECT, got %s", r.Method)
		}
		targets <- r.Host
		w.WriteHeader(http.StatusBadGateway)
	}))
	defer proxy.Close()
	address, err := url.Parse(proxy.URL)
	if err != nil {
		t.Fatal(err)
	}
	base := newCoreTransport(http.ProxyURL(address), false)
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr != address.Host {
			t.Errorf("unexpected direct connection: %s", addr)
			return nil, errors.New("direct dial")
		}
		return (&net.Dialer{}).DialContext(ctx, network, addr)
	}
	resolver := newDNSResolver(base)
	resolver.endpoints = nil
	seedResolverCache(resolver, host, dnsAlternateSubnet, ip)
	seedResolverCache(resolver, host, "", ip)
	cdn := newCDNTransport(base, resolver)
	ctx := context.WithValue(context.Background(), nativeCoverNetworkKey{}, true)
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, "https://"+host+"/cover", nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := cdn.RoundTrip(req); err == nil {
		t.Fatal("unexpected success on failed proxy")
	}
	if len(targets) != 3 || <-targets != host+":443" || <-targets != ip+":443" || <-targets != host+":443" {
		t.Fatal("expected original host, fallback IP, original host via proxy")
	}
	cdn.preferred[cdnRouteKey(req, address)] = cdnRoute{address: ip, expires: time.Now().Add(time.Minute)}
	if _, err := cdn.RoundTrip(req); err == nil {
		t.Fatal("unexpected proxy success")
	}
	if len(targets) != 2 || <-targets != ip+":443" || <-targets != host+":443" {
		t.Fatal("expected stale IP and original host through proxy")
	}
	cdn.CloseIdleConnections()
}

func TestCDNTransportRetriesOriginalHostAfterFailedAddresses(t *testing.T) {
	const host = "media.example.test"
	for _, tc := range []struct {
		name, method                   string
		body, cancel, failFinal, cover bool
		wantCalls                      int32
	}{
		{name: "GET recovers", method: http.MethodGet, wantCalls: 2},
		{name: "CDN HEAD recovers", method: http.MethodHead, cover: true, wantCalls: 2},
		{name: "no retry loop", method: http.MethodGet, failFinal: true, wantCalls: 2},
		{name: "cancelled", method: http.MethodGet, cancel: true, wantCalls: 1},
		{name: "POST", method: http.MethodPost, body: true, wantCalls: 1},
		{name: "GET with body", method: http.MethodGet, body: true, wantCalls: 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			ctx = context.WithValue(ctx, nativeCoverNetworkKey{}, tc.cover)
			server, pool := newTLSServerForHost(t, host, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.TLS.ServerName != host || r.Host != host || r.Header.Get("Range") != "bytes=10-" {
					t.Error("lost SNI, host or range on retry")
				}
				w.WriteHeader(http.StatusPartialContent)
			}))
			base := newCoreTransport(nil, false)
			base.TLSClientConfig.RootCAs = pool
			var domains, pins atomic.Int32
			base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
				if address == host+":443" {
					if domains.Add(1) == 2 && !tc.failFinal {
						return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
					}
					return nil, &net.DNSError{Err: "not found", Name: host}
				}
				pins.Add(1)
				if tc.cancel {
					cancel()
				}
				return nil, errors.New("unreachable")
			}
			resolver := newDNSResolver(base)
			resolver.endpoints = nil
			ctx = withProxySource(ctx, "example")
			for _, subnet := range []string{"", dnsAlternateSubnet} {
				resolver.cache[dnsCacheKey(ctx, host, subnet, "A")] = dnsCacheEntry{addresses: []string{"192.0.2.4"}, expires: time.Now().Add(time.Minute)}
			}
			cdn := newCDNTransport(base, resolver)
			var events []diagnosticEvent
			cdn.record = func(event diagnosticEvent) { events = append(events, event) }
			var body io.Reader
			if tc.body {
				body = strings.NewReader("data")
			}
			req, err := http.NewRequestWithContext(ctx, tc.method, "https://"+host+"/item?token=hidden", body)
			if err != nil {
				t.Fatal(err)
			}
			req.Header.Set("Range", "bytes=10-")
			resp, err := cdn.RoundTrip(req)
			if resp != nil {
				defer resp.Body.Close()
			}
			if domains.Load() != tc.wantCalls || pins.Load() != 1 {
				t.Fatalf("domains=%d pins=%d error=%v", domains.Load(), pins.Load(), err)
			}
			if tc.wantCalls == 2 {
				if len(events) != 1 || events[0].Source != "example" || events[0].Event != "network.hostname_retry" || events[0].Host != "" || strings.Contains(events[0].Message, "hidden") {
					t.Fatalf("unexpected retry diagnostics: %+v", events)
				}
			} else if tc.cancel {
				if len(events) != 0 {
					t.Fatalf("unexpected events after cancellation: %+v", events)
				}
			} else if len(events) != 1 || events[0].Event != "network.fallback" || events[0].Source != "example" || strings.Contains(events[0].Message, "hidden") {
				t.Fatalf("unexpected fallback diagnostics: %+v", events)
			}
			if tc.wantCalls == 2 && !tc.failFinal {
				if err != nil || resp.StatusCode != http.StatusPartialContent {
					t.Fatalf("retry failed: %v", err)
				}
			} else if err == nil || tc.cancel && !errors.Is(err, context.Canceled) {
				t.Fatalf("unexpected error: %v", err)
			}
		})
	}
}

func TestCDNTransportResolvedIncludesDoHFailureReason(t *testing.T) {
	const targetHost = "log.snssdk.com"
	base := newCoreTransport(nil, false)
	base.DialContext = func(ctx context.Context, network, address string) (net.Conn, error) {
		return nil, errors.New("connect: permission denied")
	}

	resolver := newDNSResolver(base)
	resolver.endpoints = []string{"https://223.5.5.5/resolve"}
	cdn := newCDNTransport(base, resolver)

	request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+targetHost+"/service/2/device_register/", bytes.NewReader([]byte("{}")))
	if err != nil {
		t.Fatal(err)
	}
	initialErr := &net.DNSError{Err: "no such host", Name: targetHost, IsNotFound: true}
	_, err = cdn.roundTripResolved(request, nil, request.URL.Host, []string{"", dnsAlternateSubnet}, map[string]bool{}, initialErr, cdn.resolver.generation.Load())
	if err == nil {
		t.Fatal("expected error")
	}
	msg := err.Error()
	if !strings.Contains(msg, "备用 DNS 查询失败") || !strings.Contains(msg, "permission denied") || !strings.Contains(msg, "no such host") {
		t.Fatalf("error = %q, want DoH failure cause and initial error", msg)
	}
}

func TestCDNTransportResolvedNoUntriedAddressesKeepsDistinctMessage(t *testing.T) {
	const targetHost = "log.snssdk.com"
	base := newCoreTransport(nil, false)
	resolver := newDNSResolver(base)
	resolver.endpoints = nil
	seedResolverCache(resolver, targetHost, "", "117.33.188.99")
	cdn := newCDNTransport(base, resolver)

	request, err := http.NewRequestWithContext(context.Background(), http.MethodPost, "https://"+targetHost+"/service/2/device_register/", bytes.NewReader([]byte("{}")))
	if err != nil {
		t.Fatal(err)
	}
	_, err = cdn.roundTripResolved(request, nil, request.URL.Host, []string{"", dnsAlternateSubnet}, map[string]bool{"117.33.188.99": true}, errors.New("dial failed"), cdn.resolver.generation.Load())
	if err == nil {
		t.Fatal("expected error")
	}
	if !strings.Contains(err.Error(), "备用 DNS 没有查到可再尝试的地址") {
		t.Fatalf("error = %q, want no-untried-address message", err.Error())
	}
}
