package core

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/httptrace"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type cdnRoute struct {
	address string
	expires time.Time
}

type cdnTransport struct {
	base       *http.Transport
	resolver   *dnsResolver
	record     func(diagnosticEvent)
	mu         sync.Mutex
	transports map[string]*http.Transport
	preferred  map[string]cdnRoute
}

func newCDNTransport(base *http.Transport, resolver *dnsResolver) *cdnTransport {
	return &cdnTransport{base: base, resolver: resolver, transports: map[string]*http.Transport{}, preferred: map[string]cdnRoute{}}
}

func (transport *cdnTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	if request.Body != nil && request.Body != http.NoBody && request.GetBody == nil {
		return transport.roundTripWithFallback(request)
	}
	if request.URL.Scheme != "https" || (!protectedCDNHost(request.URL.Hostname()) && request.Context().Value(nativeCoverNetworkKey{}) != true) || (request.Method != http.MethodGet && request.Method != http.MethodHead) {
		return transport.roundTripWithFallback(request)
	}
	var proxyURL *url.URL
	var err error
	if transport.base.Proxy != nil {
		proxyURL, err = transport.base.Proxy(request)
		if err != nil {
			return nil, err
		}
	}
	routeKey := request.URL.Host
	if proxyURL != nil {
		routeKey += "|" + proxyURL.String()
	}
	transport.mu.Lock()
	preferred := transport.preferred[routeKey]
	transport.mu.Unlock()
	tried := map[string]bool{}
	var response *http.Response
	if preferred.address != "" && time.Now().Before(preferred.expires) {
		tried[preferred.address] = true
		response, err = transport.roundTripAddress(request, proxyURL, routeKey, preferred.address)
		if err == nil {
			return response, nil
		}
		if shouldResetOnTransportError(request.Context(), err) {
			transport.invalidateRoute(routeKey, preferred.address)
		}
	} else {
		response, err = transport.base.RoundTrip(request)
		if err == nil {
			return response, nil
		}
		if shouldResetOnTransportError(request.Context(), err) {
			transport.base.CloseIdleConnections()
		}
	}
	if request.Context().Err() != nil {
		return nil, request.Context().Err()
	}
	return transport.roundTripResolved(request, proxyURL, routeKey, []string{dnsAlternateSubnet, ""}, tried, err)
}

func (transport *cdnTransport) invalidateRoute(routeKey, address string) {
	transport.mu.Lock()
	if current, ok := transport.preferred[routeKey]; ok && current.address == address {
		delete(transport.preferred, routeKey)
	}
	key := routeKey + "|" + address
	pinned := transport.transports[key]
	delete(transport.transports, key)
	transport.mu.Unlock()
	if pinned != nil {
		pinned.CloseIdleConnections()
	}
}

func (transport *cdnTransport) roundTripResolved(request *http.Request, proxyURL *url.URL, routeKey string, subnets []string, tried map[string]bool, lastErr error) (*http.Response, error) {
	initialErr := lastErr
	attempts := 0
	hadLookupSuccess := false
	var lastLookupErr error
	for _, subnet := range subnets {
		entry, lookupErr := transport.resolver.lookupEntry(request.Context(), request.URL.Hostname(), subnet)
		if lookupErr != nil {
			if request.Context().Err() != nil {
				return nil, request.Context().Err()
			}
			lastLookupErr = lookupErr
			continue
		}
		hadLookupSuccess = true
		for _, address := range entry.addresses {
			if tried[address] || attempts >= 4 {
				continue
			}
			tried[address] = true
			attempts++
			response, err := transport.roundTripAddress(request, proxyURL, routeKey, address)
			if err == nil {
				transport.mu.Lock()
				transport.preferred[routeKey] = cdnRoute{address: address, expires: entry.expires}
				transport.mu.Unlock()
				return response, nil
			}
			if shouldResetOnTransportError(request.Context(), err) {
				transport.invalidateRoute(routeKey, address)
			}
			if request.Context().Err() != nil {
				return nil, request.Context().Err()
			}
			lastErr = err
		}
	}
	if attempts == 0 {
		if !hadLookupSuccess && lastLookupErr != nil {
			return nil, fmt.Errorf("资源 %s 连接失败（备用 DNS 查询失败：%v）: %w", request.URL.Hostname(), PublicError(lastLookupErr), PublicError(lastErr))
		}
		return nil, fmt.Errorf("资源 %s 连接失败（备用 DNS 没有查到可再尝试的地址）: %w", request.URL.Hostname(), PublicError(lastErr))
	}
	if err := request.Context().Err(); err != nil {
		return nil, err
	}
	if (request.Method == http.MethodGet || request.Method == http.MethodHead) &&
		(request.Body == nil || request.Body == http.NoBody) && canFallbackToDoH(request) {
		response, err := transport.base.RoundTrip(request)
		if ctxErr := request.Context().Err(); err != nil && ctxErr != nil {
			return nil, ctxErr
		}
		if transport.record != nil {
			source, _ := request.Context().Value(proxySourceKey{}).(string)
			level, result := "info", "已收到响应"
			if err != nil {
				level, result = "warning", "连接失败"
			}
			event := diagnosticEvent{Event: "network.hostname_retry", Level: level, Source: source,
				Message: fmt.Sprintf("原始域名重试%s initial=%s attempts=%d fallback=%s retry=%s", result, nativeStreamError(initialErr), attempts, nativeStreamError(lastErr), nativeStreamError(err))}
			if response != nil {
				event.HTTPStatus = response.StatusCode
			}
			transport.record(event)
		}
		if err == nil {
			return response, nil
		}
		return nil, fmt.Errorf("资源 %s 连接失败（已尝试备用 DNS 地址，原始域名重试失败）: %w", request.URL.Hostname(), PublicError(err))
	}
	return nil, fmt.Errorf("资源 %s 连接失败（已尝试备用 DNS 地址）: %w", request.URL.Hostname(), PublicError(lastErr))
}

func (transport *cdnTransport) roundTripAddress(request *http.Request, proxyURL *url.URL, routeKey, address string) (*http.Response, error) {
	pinned := transport.pinnedTransport(request.URL.Hostname(), proxyURL, routeKey, address)
	upstream := request.Clone(request.Context())
	upstream.Host = request.Host
	if upstream.Host == "" {
		upstream.Host = request.URL.Host
	}
	upstream.URL.Host = address
	if request.Body != nil && request.Body != http.NoBody {
		body, err := request.GetBody()
		if err != nil {
			return nil, err
		}
		upstream.Body = body
	}
	if port := request.URL.Port(); port != "" {
		upstream.URL.Host = net.JoinHostPort(address, port)
	}
	response, err := pinned.RoundTrip(upstream)
	if response != nil {
		response.Request = request
	}
	return response, err
}

func (transport *cdnTransport) pinnedTransport(host string, proxyURL *url.URL, routeKey, address string) *http.Transport {
	transport.mu.Lock()
	defer transport.mu.Unlock()
	key := routeKey + "|" + address
	if existing := transport.transports[key]; existing != nil {
		return existing
	}
	pinned := transport.base.Clone()
	if pinned.TLSClientConfig == nil {
		pinned.TLSClientConfig = &tls.Config{}
	}
	pinned.TLSClientConfig.ServerName = host
	pinned.Proxy = wrapPublicSafeProxy(http.ProxyURL(proxyURL))
	if proxyURL != nil && proxyURL.Scheme == "https" {
		plainProxy := *proxyURL
		plainProxy.Scheme = "http"
		if plainProxy.Port() == "" {
			plainProxy.Host = net.JoinHostPort(proxyURL.Hostname(), "443")
		}
		pinned.Proxy = wrapPublicSafeProxy(http.ProxyURL(&plainProxy))
		pinned.DialContext = transport.tlsProxyDialer(proxyURL.Hostname())
	}
	if len(transport.transports) >= 32 {
		for expiredKey, expiredTransport := range transport.transports {
			expiredTransport.CloseIdleConnections()
			delete(transport.transports, expiredKey)
			break
		}
	}
	transport.transports[key] = pinned
	return pinned
}

func (transport *cdnTransport) tlsProxyDialer(host string) func(context.Context, string, string) (net.Conn, error) {
	return func(ctx context.Context, network, address string) (net.Conn, error) {
		dial := transport.base.DialContext
		if dial == nil {
			dialer := &net.Dialer{Timeout: coreDialTimeout, KeepAlive: coreDialKeepAlive}
			dial = dialer.DialContext
		}
		connection, err := dial(ctx, network, address)
		if err != nil {
			return nil, err
		}
		config := &tls.Config{}
		if transport.base.TLSClientConfig != nil {
			config = transport.base.TLSClientConfig.Clone()
		}
		config.ServerName = host
		config.NextProtos = []string{"http/1.1"}
		secured := tls.Client(connection, config)
		if transport.base.TLSHandshakeTimeout > 0 {
			var cancel context.CancelFunc
			ctx, cancel = context.WithTimeout(ctx, transport.base.TLSHandshakeTimeout)
			defer cancel()
		}
		if err := secured.HandshakeContext(ctx); err != nil {
			connection.Close()
			return nil, err
		}
		return secured, nil
	}
}

func (transport *cdnTransport) closeIdleConnectionsOnly() {
	transport.base.CloseIdleConnections()
}

func (transport *cdnTransport) CloseIdleConnections() {
	transport.base.CloseIdleConnections()
	if transport.resolver != nil {
		transport.resolver.reset()
	}
	transport.mu.Lock()
	defer transport.mu.Unlock()
	for key, pinned := range transport.transports {
		pinned.CloseIdleConnections()
		delete(transport.transports, key)
	}
	transport.preferred = map[string]cdnRoute{}
}

func (transport *cdnTransport) roundTripWithFallback(request *http.Request) (*http.Response, error) {
	if !canFallbackToDoH(request) {
		response, err := transport.base.RoundTrip(request)
		if err != nil && shouldResetOnTransportError(request.Context(), err) {
			transport.base.CloseIdleConnections()
		}
		return response, err
	}
	var gotConn atomic.Bool
	var preConnectFailed atomic.Bool
	var attemptedMu sync.Mutex
	attemptedIPs := map[string]bool{}
	trace := &httptrace.ClientTrace{
		GotConn: func(httptrace.GotConnInfo) {
			gotConn.Store(true)
		},
		DNSDone: func(info httptrace.DNSDoneInfo) {
			if info.Err != nil {
				preConnectFailed.Store(true)
			}
		},
		ConnectDone: func(_, addr string, err error) {
			if err != nil {
				preConnectFailed.Store(true)
			}
			if host, _, splitErr := net.SplitHostPort(addr); splitErr == nil {
				if ip := net.ParseIP(host); ip != nil {
					attemptedMu.Lock()
					attemptedIPs[ip.String()] = true
					attemptedMu.Unlock()
				}
			}
		},
		TLSHandshakeDone: func(_ tls.ConnectionState, err error) {
			if err != nil {
				preConnectFailed.Store(true)
			}
		},
	}
	tracedRequest := request.WithContext(httptrace.WithClientTrace(request.Context(), trace))
	response, err := transport.base.RoundTrip(tracedRequest)
	if err == nil {
		if response != nil {
			response.Request = request
		}
		return response, nil
	}
	if shouldResetOnTransportError(request.Context(), err) {
		transport.base.CloseIdleConnections()
	}
	if request.Context().Err() != nil || gotConn.Load() || (!preConnectFailed.Load() && !isPreConnectTransportError(err)) {
		return nil, err
	}
	if transport.hasProxy(request) {
		return nil, err
	}
	tried := map[string]bool{}
	attemptedMu.Lock()
	for ip := range attemptedIPs {
		tried[ip] = true
	}
	attemptedMu.Unlock()
	if ip := dialErrorIP(err); ip != "" {
		tried[ip] = true
	}
	return transport.roundTripResolved(request, nil, request.URL.Host, []string{"", dnsAlternateSubnet}, tried, err)
}

func (transport *cdnTransport) hasProxy(request *http.Request) bool {
	if transport.base.Proxy == nil {
		return false
	}
	proxyURL, proxyErr := transport.base.Proxy(request)
	return proxyErr != nil || proxyURL != nil
}

func canFallbackToDoH(request *http.Request) bool {
	if request.URL == nil || (request.URL.Scheme != "http" && request.URL.Scheme != "https") {
		return false
	}
	host := strings.TrimSuffix(request.URL.Hostname(), ".")
	if host == "" || net.ParseIP(host) != nil || strings.EqualFold(host, "localhost") || !strings.Contains(host, ".") {
		return false
	}
	return request.Body == nil || request.Body == http.NoBody || request.GetBody != nil
}

func isPreConnectTransportError(err error) bool {
	var lookupErr *net.DNSError
	if errors.As(err, &lookupErr) {
		return true
	}
	var dialErr *net.OpError
	if errors.As(err, &dialErr) && dialErr.Op == "dial" {
		return true
	}
	var certVerifyErr *tls.CertificateVerificationError
	var recordHeaderErr tls.RecordHeaderError
	var alertErr tls.AlertError
	var hostnameErr x509.HostnameError
	var unknownAuthErr x509.UnknownAuthorityError
	var certInvalidErr x509.CertificateInvalidError
	return errors.As(err, &certVerifyErr) ||
		errors.As(err, &recordHeaderErr) ||
		errors.As(err, &alertErr) ||
		errors.As(err, &hostnameErr) ||
		errors.As(err, &unknownAuthErr) ||
		errors.As(err, &certInvalidErr)
}

func dialErrorIP(err error) string {
	var dialErr *net.OpError
	if !errors.As(err, &dialErr) || dialErr.Op != "dial" {
		return ""
	}
	address, ok := dialErr.Addr.(*net.TCPAddr)
	if !ok || address == nil || address.IP == nil {
		return ""
	}
	return address.IP.String()
}
