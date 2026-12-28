package core

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	fhttp "github.com/bogdanfinn/fhttp"
)

type stubBrowserClient struct {
	closed atomic.Int32
}

func (client *stubBrowserClient) Do(*fhttp.Request) (*fhttp.Response, error) {
	return nil, errors.New("unused")
}

func (client *stubBrowserClient) CloseIdleConnections() {
	client.closed.Add(1)
}

func assertCoreTransportConfigured(t *testing.T, name string, transport *http.Transport) {
	t.Helper()
	if transport == nil {
		t.Fatalf("%s transport is nil", name)
	}
	if transport.DialContext == nil {
		t.Fatalf("%s DialContext is nil", name)
	}
	if transport.ResponseHeaderTimeout <= 0 {
		t.Fatalf("%s ResponseHeaderTimeout = %v", name, transport.ResponseHeaderTimeout)
	}
	if transport.IdleConnTimeout <= 0 {
		t.Fatalf("%s IdleConnTimeout = %v", name, transport.IdleConnTimeout)
	}
	if !transport.ForceAttemptHTTP2 {
		t.Fatalf("%s ForceAttemptHTTP2 is false", name)
	}
	if transport.HTTP2 == nil || transport.HTTP2.SendPingTimeout <= 0 || transport.HTTP2.PingTimeout <= 0 || transport.HTTP2.WriteByteTimeout <= 0 {
		t.Fatalf("%s HTTP2 config incomplete: %+v", name, transport.HTTP2)
	}
}

func TestCoreTransportsConfigureTimeoutsAndHTTP2HealthChecks(t *testing.T) {
	engine, err := newNativeEngine(t.TempDir(), t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	browser, ok := engine.downloader.client.Transport.(*huangguoBrowserTransport)
	if !ok {
		t.Fatalf("client transport = %T", engine.downloader.client.Transport)
	}
	cdn, ok := browser.base.(*cdnTransport)
	if !ok {
		t.Fatalf("browser base transport = %T", browser.base)
	}
	assertCoreTransportConfigured(t, "base", cdn.base)

	dnsTransport, ok := cdn.resolver.client.Transport.(*http.Transport)
	if !ok {
		t.Fatalf("dns transport = %T", cdn.resolver.client.Transport)
	}
	assertCoreTransportConfigured(t, "dns", dnsTransport)

	pinned := cdn.pinnedTransport("media.example", nil, "media.example", "1.1.1.1", cdn.resolver.generation.Load())
	assertCoreTransportConfigured(t, "cdnPinned", pinned)

	direct := engine.downloader.directClient()
	if direct.Timeout <= 0 {
		t.Fatalf("direct client Timeout = %v", direct.Timeout)
	}
	directTransport, ok := direct.Transport.(*http.Transport)
	if !ok {
		t.Fatalf("direct transport = %T", direct.Transport)
	}
	assertCoreTransportConfigured(t, "direct", directTransport)

	castTransport, ok := castClient.Transport.(*http.Transport)
	if !ok {
		t.Fatalf("cast transport = %T", castClient.Transport)
	}
	if castTransport.DialContext == nil || castTransport.ResponseHeaderTimeout <= 0 || castTransport.IdleConnTimeout <= 0 {
		t.Fatalf("cast transport incomplete: %+v", castTransport)
	}
	if castTransport.Proxy != nil {
		t.Fatal("cast transport unexpectedly sets Proxy")
	}
}

func TestResetNetworkClosesIdleConnectionsAndClearsCaches(t *testing.T) {
	var newConns atomic.Int32
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = writer.Write([]byte("ok"))
	}))
	server.Config.ConnState = func(_ net.Conn, state http.ConnState) {
		if state == http.StateNew {
			newConns.Add(1)
		}
	}
	server.Start()
	defer server.Close()

	engine, err := newNativeEngine(t.TempDir(), t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()

	fetchOnce := func(direct bool) {
		t.Helper()
		response, err := engine.downloader.Fetch(ctx, HTTPRequest{
			Label:  "测试",
			Method: http.MethodGet,
			URL:    server.URL + "/ping",
			Direct: direct,
		})
		if err != nil || string(response.Body) != "ok" {
			t.Fatalf("fetch(direct=%v) = %+v, %v", direct, response, err)
		}
	}

	fetchOnce(false)
	fetchOnce(false)
	if got := newConns.Load(); got != 1 {
		t.Fatalf("main client did not reuse connection: newConns = %d", got)
	}

	fetchOnce(true)
	fetchOnce(true)
	if got := newConns.Load(); got != 2 {
		t.Fatalf("direct client did not reuse connection: newConns = %d", got)
	}

	browser := engine.downloader.client.Transport.(*huangguoBrowserTransport)
	fakeBrowser := &stubBrowserClient{}
	browser.mu.Lock()
	browser.clients["https://example.invalid|"] = fakeBrowser
	browser.mu.Unlock()

	cdn := browser.base.(*cdnTransport)
	cdn.mu.Lock()
	cdn.preferred["media.example"] = cdnRoute{address: "1.1.1.1", expires: time.Now().Add(time.Minute)}
	cdn.mu.Unlock()
	cdn.resolver.mu.Lock()
	cdn.resolver.cache["media.example|"] = dnsCacheEntry{addresses: []string{"1.1.1.1"}, expires: time.Now().Add(time.Minute)}
	cdn.resolver.mu.Unlock()

	nativeState.Lock()
	previousEngine := nativeState.engine
	nativeState.engine = engine
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		nativeState.engine = previousEngine
		nativeState.Unlock()
	})

	engine.downloader.incognito.Store("off")
	data, err := nativeDispatch(nativeInput{Action: "resetNetwork", Reason: "hidden"})
	if err != nil || data != true {
		t.Fatalf("resetNetwork = %v, %v", data, err)
	}

	log, err := os.ReadFile(engine.downloader.diagnostics.path)
	if err != nil || !strings.Contains(string(log), "reason=manual") || strings.Contains(string(log), "hidden") {
		t.Fatalf("unexpected reset log: %s %v", log, err)
	}
	if fakeBrowser.closed.Load() != 1 {
		t.Fatalf("browser client CloseIdleConnections count = %d, want 1", fakeBrowser.closed.Load())
	}
	browser.mu.Lock()
	browserClients := len(browser.clients)
	browser.mu.Unlock()
	if browserClients != 0 {
		t.Fatalf("browser clients remaining = %d", browserClients)
	}
	cdn.mu.Lock()
	preferredCount := len(cdn.preferred)
	cdn.mu.Unlock()
	if preferredCount != 0 {
		t.Fatalf("cdn preferred remaining = %d", preferredCount)
	}
	cdn.resolver.mu.Lock()
	dnsCacheCount := len(cdn.resolver.cache)
	cdn.resolver.mu.Unlock()
	if dnsCacheCount != 0 {
		t.Fatalf("dns cache remaining = %d", dnsCacheCount)
	}

	fetchOnce(false)
	fetchOnce(true)
	if got := newConns.Load(); got != 4 {
		t.Fatalf("resetNetwork did not close both main and direct idle connections: newConns = %d, want 4", got)
	}

	for _, expected := range []bool{true, false} {
		data, err := nativeDispatch(nativeInput{Action: "updateSystemProxy", SystemProxy: nativeSystemProxy{Bypass: []string{"127.0.0.1"}}})
		if err != nil || data.(map[string]bool)["changed"] != expected {
			t.Fatalf("updateSystemProxy: %v, %v", data, err)
		}
	}
	fetchOnce(true)
	if got := newConns.Load(); got != 5 {
		t.Fatalf("updateSystemProxy did not close direct idle connection: newConns = %d, want 5", got)
	}
}

func TestTransportTimeoutResetsIdlePoolWithoutAffectingCallerCancel(t *testing.T) {
	var idleNewConns atomic.Int32
	idleServer := httptest.NewUnstartedServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = writer.Write([]byte("ok"))
	}))
	idleServer.Config.ConnState = func(_ net.Conn, state http.ConnState) {
		if state == http.StateNew {
			idleNewConns.Add(1)
		}
	}
	idleServer.Start()
	defer idleServer.Close()

	hangServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		<-request.Context().Done()
	}))
	defer hangServer.Close()

	engine, err := newNativeEngine(t.TempDir(), t.TempDir(), "")
	if err != nil {
		t.Fatal(err)
	}
	d := engine.downloader
	ctx := context.Background()

	if _, err := d.Fetch(ctx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: idleServer.URL}); err != nil {
		t.Fatal(err)
	}
	if _, err := d.Fetch(ctx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: idleServer.URL, Direct: true}); err != nil {
		t.Fatal(err)
	}
	if got := idleNewConns.Load(); got != 2 {
		t.Fatalf("initial newConns = %d, want 2", got)
	}

	cancelCtx, cancel := context.WithCancel(ctx)
	go func() {
		time.Sleep(40 * time.Millisecond)
		cancel()
	}()
	if _, err := d.Fetch(cancelCtx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: hangServer.URL}); err == nil {
		t.Fatal("canceled request unexpectedly succeeded")
	}

	if _, err := d.Fetch(ctx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: idleServer.URL}); err != nil {
		t.Fatal(err)
	}
	if got := idleNewConns.Load(); got != 2 {
		t.Fatalf("caller cancel closed unrelated idle connection: newConns = %d, want 2", got)
	}

	if _, err := d.Fetch(ctx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: hangServer.URL, Timeout: 60 * time.Millisecond}); err == nil {
		t.Fatal("timed out main request unexpectedly succeeded")
	}
	if _, err := d.Fetch(ctx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: idleServer.URL}); err != nil {
		t.Fatal(err)
	}
	if got := idleNewConns.Load(); got != 3 {
		t.Fatalf("main timeout did not reset idle connection pool: newConns = %d, want 3", got)
	}

	if _, err := d.Fetch(ctx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: hangServer.URL, Direct: true, Timeout: 60 * time.Millisecond}); err == nil {
		t.Fatal("timed out direct request unexpectedly succeeded")
	}
	if _, err := d.Fetch(ctx, HTTPRequest{Label: "测试", Method: http.MethodGet, URL: idleServer.URL, Direct: true}); err != nil {
		t.Fatal(err)
	}
	if got := idleNewConns.Load(); got != 4 {
		t.Fatalf("direct timeout did not reset direct idle connection pool: newConns = %d, want 4", got)
	}
}

func TestCDNTransportInvalidatesPreferredRouteOnError(t *testing.T) {
	closedListener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	_, port, _ := net.SplitHostPort(closedListener.Addr().String())
	_ = closedListener.Close()

	base := newCoreTransport(nil, false)
	resolver := newDNSResolver(base)
	resolver.endpoints = nil
	cdn := newCDNTransport(base, resolver)

	routeKey := "cover.example.invalid:" + port
	cdn.mu.Lock()
	cdn.preferred[routeKey] = cdnRoute{address: "127.0.0.1", expires: time.Now().Add(time.Minute)}
	cdn.mu.Unlock()

	ctx := context.WithValue(context.Background(), nativeCoverNetworkKey{}, true)
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://"+routeKey+"/a.jpg", nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := cdn.RoundTrip(request); err == nil {
		t.Fatal("dead preferred CDN route unexpectedly succeeded")
	}

	cdn.mu.Lock()
	_, stillPreferred := cdn.preferred[routeKey]
	_, stillPinned := cdn.transports[routeKey+"|127.0.0.1"]
	cdn.mu.Unlock()
	if stillPreferred || stillPinned {
		t.Fatalf("stale preferred CDN route remained cached: preferred=%v pinned=%v", stillPreferred, stillPinned)
	}
}

func TestReserveReleasesGateImmediatelyOnCancelAndFailure(t *testing.T) {
	d := &Downloader{limiter: newRequestLimiter(3, 0)}

	t.Run("context cancel releases gate immediately", func(t *testing.T) {
		ctx1, cancel1 := context.WithCancel(context.Background())
		ticket, err := d.Reserve(ctx1, "https://gate.example.invalid/a", "")
		if err != nil {
			t.Fatal(err)
		}

		waitCtx, waitCancel := context.WithTimeout(context.Background(), time.Second)
		defer waitCancel()
		acquired := make(chan error, 1)
		go func() {
			nextTicket, reserveErr := d.Reserve(waitCtx, "https://gate.example.invalid/b", "")
			if reserveErr == nil {
				d.ReleaseReservation(nextTicket)
			}
			acquired <- reserveErr
		}()

		time.Sleep(25 * time.Millisecond)
		select {
		case err := <-acquired:
			t.Fatalf("second reserve did not wait for busy gate: %v", err)
		default:
		}

		start := time.Now()
		cancel1()
		if err := <-acquired; err != nil {
			t.Fatalf("second reserve failed after cancel: %v", err)
		}
		if elapsed := time.Since(start); elapsed > 500*time.Millisecond {
			t.Fatalf("gate took %v to release after cancel", elapsed)
		}
		if _, err := d.Fetch(context.Background(), HTTPRequest{Label: "测试", Method: http.MethodGet, URL: "https://gate.example.invalid/a", Ticket: ticket}); err == nil {
			t.Fatal("expired ticket was accepted")
		}
	})

	t.Run("fetch request creation error releases ticket immediately", func(t *testing.T) {
		ticket, err := d.Reserve(context.Background(), "https://gate-bad.example.invalid/a", "")
		if err != nil {
			t.Fatal(err)
		}
		if _, err := d.Fetch(context.Background(), HTTPRequest{Label: "测试", Method: http.MethodGet, URL: "://invalid", Ticket: ticket}); err == nil {
			t.Fatal("invalid fetch URL unexpectedly succeeded")
		}
		nextCtx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
		defer cancel()
		nextTicket, err := d.Reserve(nextCtx, "https://gate-bad.example.invalid/b", "")
		if err != nil {
			t.Fatalf("gate remained locked after fetch creation error: %v", err)
		}
		d.ReleaseReservation(nextTicket)
	})

	t.Run("js module exception and disallowed host release reservation immediately", func(t *testing.T) {
		server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
			_, _ = writer.Write([]byte("ok"))
		}))
		defer server.Close()

		host, _, _ := net.SplitHostPort(server.Listener.Addr().String())
		directory := writeTestModule(t, `{"id":"reservetest","name":"预约测试","runtime":"js","api":1,"adult":false,"hosts":["`+host+`"]}`, `
module.exports = {
  categories(force) {
    const ticket = host.reserve({ url: "`+server.URL+`/a" });
    if (force) {
      throw new Error("aborted before fetch");
    }
    const response = host.fetch({ url: "`+server.URL+`/ok", ticket });
    return [{ id: "ok", name: response.body }];
  },
  catalogPage() {
    const ticket = host.reserve({ url: "`+server.URL+`/b" });
    try {
      host.fetch({ url: "https://disallowed.invalid/x", ticket });
    } catch (error) {
      const nextTicket = host.reserve({ url: "`+server.URL+`/c" });
      const response = host.fetch({ url: "`+server.URL+`/ok", ticket: nextTicket });
      return { items: [{ id: host.dramaId("1"), title: response.body }], hasMore: false };
    }
    return { items: [], hasMore: false };
  },
};`)
		module, err := readModule(directory)
		if err != nil {
			t.Fatal(err)
		}
		downloader := &Downloader{client: server.Client(), limiter: newRequestLimiter(3, 0)}
		p := module.provider(downloader)

		if _, err := p.Categories(context.Background(), true); err == nil {
			t.Fatal("expected JS error after reserve")
		}

		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		categories, err := p.Categories(ctx, false)
		if err != nil || len(categories) != 1 || categories[0].Name != "ok" {
			t.Fatalf("categories after exception = %+v, %v", categories, err)
		}

		items, _, err := p.CatalogPage(ctx, 1, "")
		if err != nil || len(items) != 1 || items[0].Title != "ok" {
			t.Fatalf("catalog after disallowed host = %+v, %v", items, err)
		}

		downloader.limiter.mu.Lock()
		active := downloader.limiter.active
		downloader.limiter.mu.Unlock()
		if active != 0 {
			t.Fatalf("limiter active count = %d, want 0", active)
		}
	})
}
