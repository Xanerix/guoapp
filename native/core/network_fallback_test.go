package core

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func TestCDNTransportStalePreferredRetriesHostname(t *testing.T) {
	const host = "assets.example.test"
	const ip = "192.0.2.10"
	server, pool := newTLSServerForHost(t, host, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	base := newCoreTransport(nil, false)
	base.TLSClientConfig.RootCAs = pool
	var pins, domains atomic.Int32
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr == host+":443" {
			domains.Add(1)
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}
		pins.Add(1)
		return nil, errors.New("stale cached IP")
	}
	resolver := newDNSResolver(base)
	resolver.endpoints = nil
	for _, subnet := range []string{"", dnsAlternateSubnet} {
		seedResolverCache(resolver, host, subnet, ip)
	}
	cdn := newCDNTransport(base, resolver)
	defer cdn.CloseIdleConnections()
	cdn.preferred[host] = cdnRoute{address: ip, expires: time.Now().Add(time.Minute)}
	req, err := http.NewRequestWithContext(context.WithValue(context.Background(), nativeCoverNetworkKey{}, true), http.MethodGet, "https://"+host+"/cover", nil)
	if err != nil {
		t.Fatal(err)
	}
	res, err := cdn.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if res.StatusCode != 204 || pins.Load() != 1 || domains.Load() != 1 {
		t.Fatalf("status=%d pinCalls=%d hostnameCalls=%d", res.StatusCode, pins.Load(), domains.Load())
	}
}

func TestDNSResolverResetDuringLookup(t *testing.T) {
	const host = "assets.example.test"
	r := newDNSResolver(newCoreTransport(nil, false))
	r.endpoints = []string{"https://example.test/dns"}
	started, release := make(chan struct{}), make(chan struct{})
	var calls atomic.Int32
	r.client.Transport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
		n := calls.Add(1)
		if n == 1 {
			close(started)
			<-release
		}
		body := fmt.Sprintf(`{"Status":0,"Answer":[{"type":1,"TTL":200,"data":"1.1.1.%d"}]}`, n)
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}, nil
	})
	done := make(chan error, 1)
	go func() { _, _, err := r.lookup(context.Background(), host, "", "A", r.generation.Load()); done <- err }()
	<-started
	r.reset()
	close(release)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	got, _, err := r.lookup(context.Background(), host, "", "A", r.generation.Load())
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("post-reset calls=%d addresses=%v", calls.Load(), got.addresses)
	if calls.Load() != 2 || got.addresses[0] != "1.1.1.2" {
		t.Fatal("stale result survived reset")
	}
}

func TestCDNTransportNeverRepeatsPOSTAfterFallbackConnected(t *testing.T) {
	var calls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		if calls.Add(1) == 1 {
			conn, _, _ := w.(http.Hijacker).Hijack()
			conn.Close()
			return
		}
		w.WriteHeader(204)
	}))
	defer server.Close()
	const host = "api.example.test"
	base := newCoreTransport(nil, false)
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr == host+":80" {
			return nil, &net.DNSError{Err: "no such host", Name: host}
		}
		return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
	}
	r := newDNSResolver(base)
	r.endpoints = nil
	seedResolverCache(r, host, "", "192.0.2.10", "192.0.2.11")
	cdn := newCDNTransport(base, r)
	defer cdn.CloseIdleConnections()
	req, _ := http.NewRequest("POST", "http://"+host+"/local-test", strings.NewReader("sample"))
	res, err := cdn.RoundTrip(req)
	if res != nil {
		res.Body.Close()
	}
	t.Logf("POST bodies received=%d err=%v", calls.Load(), err)
	if calls.Load() != 1 || err == nil {
		t.Fatal("POST repeated after server received request")
	}
}

func mockDNS(base *http.Transport, reply func(*http.Request) string) *dnsResolver {
	r := newDNSResolver(base)
	r.endpoints = []string{"https://resolver.example.test/dns"}
	r.client.Transport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
		body := reply(req)
		if err := req.Context().Err(); err != nil {
			return nil, err
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}, nil
	})
	return r
}

func TestCDNTransportIPv6Fallback(t *testing.T) {
	const host = "assets.example.test"
	const ip = "2606:4700:4700::1111"
	for _, port := range []string{"", ":8443"} {
		t.Run("https"+port, func(t *testing.T) {
			server, pool := newTLSServerForHost(t, host, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Host != host+port || r.TLS.ServerName != host || r.Header.Get("Range") != "bytes=42-" {
					t.Error("lost original host, SNI or Range")
				}
				w.WriteHeader(http.StatusPartialContent)
				_, _ = io.WriteString(w, "video")
			}))
			base := newCoreTransport(nil, false)
			base.TLSClientConfig.RootCAs = pool
			targetPort := port
			if targetPort == "" {
				targetPort = ":443"
			}
			var attempts atomic.Int32
			base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
				switch addr {
				case host + targetPort:
					return nil, &net.DNSError{Err: "not found", Name: host}
				case "1.1.1.1" + targetPort:
					attempts.Add(1)
					return nil, errors.New("unreachable")
				case "[" + ip + "]" + targetPort:
					return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
				default:
					t.Errorf("unexpected dial: %s", addr)
					return nil, errors.New("wrong order")
				}
			}
			resolver := mockDNS(base, func(req *http.Request) string {
				if req.URL.Query().Get("type") == "AAAA" {
					return `{"Answer":[{"type":28,"TTL":60,"data":"2606:4700:4700::1111"}]}`
				}
				if port == "" {
					return `{}`
				}
				return `{"Answer":[{"type":1,"TTL":60,"data":"1.1.1.1"},{"type":1,"TTL":60,"data":"1.0.0.1"}]}`
			})
			cdn := newCDNTransport(base, resolver)
			defer cdn.CloseIdleConnections()
			req, _ := http.NewRequest("GET", "https://"+host+port+"/clip", nil)
			req.Header.Set("Range", "bytes=42-")
			res, err := cdn.RoundTrip(req)
			if err != nil {
				t.Fatal(err)
			}
			defer res.Body.Close()
			b, err := io.ReadAll(res.Body)
			if err != nil || string(b) != "video" || res.Request != req || res.StatusCode != 206 || cdn.preferred[req.URL.Host].address != ip || (port != "" && attempts.Load() != 1) {
				t.Fatalf("fallback response %q, %v, route=%v", b, err, cdn.preferred)
			}
		})
	}
}

func TestDNSResolverRejectsUnsafeAAAA(t *testing.T) {
	for _, ip := range []string{"::1", "fd00::1", "fe80::1", "2001:db8::1", "::ffff:1.1.1.1", "64:ff9b::101:101", "1.1.1.1"} {
		r := mockDNS(newCoreTransport(nil, false), func(*http.Request) string { return fmt.Sprintf(`{"Answer":[{"type":28,"TTL":60,"data":%q}]}`, ip) })
		if _, _, err := r.lookup(t.Context(), "example.test", "", "AAAA", r.generation.Load()); err == nil || len(r.cache) != 0 {
			t.Errorf("accepted %s", ip)
		}
	}
}

func TestCDNTransportExhaustedCachedCandidates(t *testing.T) {
	const host = "api.example.test"
	base := newCoreTransport(nil, false)
	var pins atomic.Int32
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr != host+":80" {
			pins.Add(1)
		}
		return nil, &net.OpError{Op: "dial", Err: errors.New("offline")}
	}
	r := newDNSResolver(base)
	r.endpoints = nil
	seedResolverCache(r, host, "", "1.1.1.1", "1.1.1.2", "1.1.1.3", "1.1.1.4")
	cdn := newCDNTransport(base, r)
	defer cdn.CloseIdleConnections()
	req, _ := http.NewRequest("GET", "http://"+host, nil)
	_, err := cdn.RoundTrip(req)
	if err == nil || pins.Load() != 4 || len(r.cache) != 0 {
		t.Fatalf("attempts=%d cache=%v err=%v", pins.Load(), r.cache, err)
	}
}

func TestCDNTransportSlowAAAAStillTriesRemainingIPv4(t *testing.T) {
	const host = "api.example.test"
	base := newCoreTransport(nil, false)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	defer server.Close()
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr == "1.1.1.2:80" {
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}
		return nil, &net.OpError{Op: "dial", Err: errors.New("offline")}
	}
	r := mockDNS(base, func(req *http.Request) string { <-req.Context().Done(); return "" })
	seedResolverCache(r, host, "", "1.1.1.1", "1.1.1.2")
	cdn := newCDNTransport(base, r)
	defer cdn.CloseIdleConnections()
	ctx, cancel := context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", "http://"+host, nil)
	res, err := cdn.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
}

func TestBoundedRoundTripHeadersAndBody(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		req, _ := http.NewRequestWithContext(ctx, "GET", "https://example.test", nil)
		wait := func(r *http.Request) (*http.Response, error) { <-r.Context().Done(); return nil, r.Context().Err() }
		if _, err := boundedRoundTrip(req, time.Second, wait); !errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf("timeout=%v", err)
		}
		var stream context.Context
		send := func(r *http.Request) (*http.Response, error) {
			stream = r.Context()
			return &http.Response{Body: io.NopCloser(strings.NewReader("segment"))}, nil
		}
		res, err := boundedRoundTrip(req, time.Second, send)
		if err != nil {
			t.Fatal(err)
		}
		time.Sleep(time.Minute)
		if stream.Err() != nil || res.Request != req {
			t.Fatal("header timeout canceled the stream")
		}
		body, err := io.ReadAll(res.Body)
		res.Body.Close()
		if err != nil || string(body) != "segment" || stream.Err() == nil {
			t.Fatal("stream lifecycle mismatch")
		}
		res, err = boundedRoundTrip(req, time.Second, send)
		if err != nil {
			t.Fatal(err)
		}
		cancel()
		defer res.Body.Close()
		if !errors.Is(stream.Err(), context.Canceled) {
			t.Fatal("parent cancellation not propagated")
		}
	})
}

func TestDNSResolverConcurrentFailureAndCancellation(t *testing.T) {
	for _, cancelLeader := range []bool{false, true} {
		t.Run(fmt.Sprintf("cancelLeader=%t", cancelLeader), func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				leader, cancel := context.WithCancel(t.Context())
				defer cancel()
				release := make(chan struct{})
				var calls atomic.Int32
				r := mockDNS(newCoreTransport(nil, false), func(req *http.Request) string {
					if calls.Add(1) == 1 {
						select {
						case <-req.Context().Done():
						case <-release:
						}
						return `{"Status":2}`
					}
					return `{"Answer":[{"type":1,"TTL":30,"data":"1.1.1.1"}]}`
				})
				lookup := func(ctx context.Context) error {
					_, _, err := r.lookup(ctx, "example.test", "", "A", r.generation.Load())
					return err
				}
				first := make(chan error, 1)
				go func() { first <- lookup(leader) }()
				synctest.Wait()
				waiters := make(chan error, 8)
				for range cap(waiters) {
					go func() { waiters <- lookup(t.Context()) }()
				}
				synctest.Wait()
				if cancelLeader {
					cancel()
				} else {
					close(release)
				}
				if err := <-first; err == nil {
					t.Fatal("leader unexpectedly succeeded")
				}
				for range cap(waiters) {
					if err := <-waiters; (err == nil) != cancelLeader {
						t.Fatalf("waiter error=%v", err)
					}
				}
				want := int32(1)
				if cancelLeader {
					want++
				}
				if calls.Load() != want {
					t.Fatalf("queries=%d want %d", calls.Load(), want)
				}
			})
		})
	}
}

func TestCDNTransportRefreshesOnceAndDeduplicates(t *testing.T) {
	const host = "example.test"
	base := newCoreTransport(nil, false)
	var stale, fresh, refresh atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) }))
	defer server.Close()
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		switch addr {
		case "1.1.1.1:80":
			stale.Add(1)
		case "1.1.1.2:80":
			fresh.Add(1)
			return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
		}
		return nil, &net.OpError{Op: "dial", Err: errors.New("hidden")}
	}
	r := mockDNS(base, func(req *http.Request) string {
		if req.URL.Query().Get("type") == "AAAA" {
			return `{}`
		}
		refresh.Add(1)
		return `{"Answer":[{"type":1,"TTL":30,"data":"1.1.1.1"},{"type":1,"TTL":30,"data":"1.1.1.2"}]}`
	})
	seedResolverCache(r, host, "", "1.1.1.1")
	cdn := newCDNTransport(base, r)
	defer cdn.CloseIdleConnections()
	var event diagnosticEvent
	cdn.record = func(e diagnosticEvent) { event = e }
	req, _ := http.NewRequest("GET", "http://"+host+"/private?token=hidden", nil)
	req.Header.Set("Cookie", "session=hidden")
	res, err := cdn.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if stale.Load() != 1 || fresh.Load() != 1 || refresh.Load() != 1 || event.HTTPStatus != 204 || strings.Contains(fmt.Sprint(event), "hidden") || !strings.Contains(event.Message, "duplicates=1 attempts=2") {
		t.Fatalf("stale=%d fresh=%d refresh=%d event=%+v", stale.Load(), fresh.Load(), refresh.Load(), event)
	}
}

func TestCDNTransportResetDuringConnection(t *testing.T) {
	const host = "api.example.test"
	base := newCoreTransport(nil, false)
	r := newDNSResolver(base)
	r.endpoints = nil
	seedResolverCache(r, host, "", "1.1.1.1")
	cdn := newCDNTransport(base, r)
	defer cdn.CloseIdleConnections()
	generation := r.generation.Load()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		cdn.CloseIdleConnections()
		w.WriteHeader(204)
	}))
	defer server.Close()
	base.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr == host+":80" {
			return nil, &net.DNSError{Err: "not found", Name: host}
		}
		return (&net.Dialer{}).DialContext(ctx, network, server.Listener.Addr().String())
	}
	req, _ := http.NewRequest("GET", "http://"+host, nil)
	res, err := cdn.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if len(cdn.preferred) != 0 || len(cdn.transports) != 0 || cdn.pinnedTransport(host, nil, host, "1.1.1.1", generation) != nil {
		t.Fatal("previous network restored cached route")
	}
	seedResolverCache(r, host, "", "1.1.1.2")
	if _, _, err := r.lookup(t.Context(), host, "", "A", generation); !errors.Is(err, errNetworkChanged) {
		t.Fatalf("stale lookup: %v", err)
	}
}
