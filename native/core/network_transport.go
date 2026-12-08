package core

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http"
	"net/url"
	"time"
)

const (
	coreDialTimeout           = 10 * time.Second
	coreDialKeepAlive         = 15 * time.Second
	coreTLSHandshakeTimeout   = 10 * time.Second
	coreResponseHeaderTimeout = 20 * time.Second
	coreIdleConnTimeout       = 30 * time.Second
	coreHTTP2ReadIdleTimeout  = 15 * time.Second
	coreHTTP2PingTimeout      = 5 * time.Second
	coreHTTP2WriteByteTimeout = 10 * time.Second
)

func newCoreTransport(proxy func(*http.Request) (*url.URL, error), insecureTLS bool) *http.Transport {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	dialer := &net.Dialer{
		Timeout:   coreDialTimeout,
		KeepAlive: coreDialKeepAlive,
	}
	transport.DialContext = dialPublicSafeContext(dialer.DialContext)
	transport.TLSClientConfig = &tls.Config{
		MinVersion:         tls.VersionTLS12,
		InsecureSkipVerify: insecureTLS,
	}
	transport.TLSHandshakeTimeout = coreTLSHandshakeTimeout
	transport.ResponseHeaderTimeout = coreResponseHeaderTimeout
	transport.IdleConnTimeout = coreIdleConnTimeout
	transport.MaxIdleConns = 64
	transport.MaxIdleConnsPerHost = 16
	transport.ForceAttemptHTTP2 = true
	transport.HTTP2 = &http.HTTP2Config{
		SendPingTimeout:  coreHTTP2ReadIdleTimeout,
		PingTimeout:      coreHTTP2PingTimeout,
		WriteByteTimeout: coreHTTP2WriteByteTimeout,
	}
	transport.Proxy = wrapPublicSafeProxy(proxy)
	return transport
}

func shouldResetOnTransportError(ctx context.Context, err error) bool {
	if err == nil {
		return false
	}
	if ctx != nil && errors.Is(ctx.Err(), context.Canceled) {
		return false
	}
	return true
}

func (engine *nativeEngine) resetNetwork() {
	if engine == nil || engine.downloader == nil {
		return
	}
	engine.downloader.resetNetwork()
}

func (d *Downloader) resetNetwork() {
	if d == nil {
		return
	}
	if d.proxyRouter != nil {
		d.proxyRouter.resetCache()
	}
	if d.client != nil {
		d.client.CloseIdleConnections()
	}
	d.directMu.Lock()
	direct := d.direct
	d.directMu.Unlock()
	if direct != nil {
		direct.CloseIdleConnections()
	}
	castClient.CloseIdleConnections()
}

func (d *Downloader) resetClientConnections(client *http.Client) {
	if client == nil {
		return
	}
	if browser, ok := client.Transport.(*huangguoBrowserTransport); ok {
		browser.closeIdlePool()
		return
	}
	client.CloseIdleConnections()
}
