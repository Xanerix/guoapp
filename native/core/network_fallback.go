package core

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptrace"
	"net/url"
	"sync/atomic"
	"time"
)

func safeHostnameRetry(request *http.Request) bool {
	return (request.Method == http.MethodGet || request.Method == http.MethodHead) && (request.Body == nil || request.Body == http.NoBody) && canFallbackToDoH(request)
}

const maxFallbackAttempts = 4

type fallbackStats struct {
	attempts, answers, duplicates, hits, queries, refreshes int
	lookupTime                                              time.Duration
	lookupErr, lastErr                                      error
	retried                                                 bool
}

func (stats *fallbackStats) event(initial, result error, elapsed time.Duration) diagnosticEvent {
	event := diagnosticEvent{Event: "network.fallback", Level: "info"}
	if stats.retried {
		event.Event = "network.hostname_retry"
	}
	if result != nil {
		event.Level = "warning"
	}
	event.Message = fmt.Sprintf("initial=%s queries=%d cache_hits=%d refreshes=%d dns_ms=%d answers=%d duplicates=%d attempts=%d lookup=%s fallback=%s result=%s elapsed_ms=%d",
		nativeStreamError(initial), stats.queries, stats.hits, stats.refreshes, stats.lookupTime.Milliseconds(), stats.answers, stats.duplicates, stats.attempts,
		nativeStreamError(stats.lookupErr), nativeStreamError(stats.lastErr), nativeStreamError(result), elapsed.Milliseconds())
	return event
}

type fallbackRequest struct {
	transport  *cdnTransport
	request    *http.Request
	proxy      *url.URL
	key        string
	generation uint64
	tried      map[string]bool
	safeRetry  bool
	stats      fallbackStats
}

func (f *fallbackRequest) active(ctx context.Context) bool {
	return f.stats.attempts < maxFallbackAttempts && ctx.Err() == nil && f.generation == f.transport.resolver.generation.Load()
}

func (f *fallbackRequest) addresses(ctx context.Context, subnet, kind string) (dnsCacheEntry, bool) {
	before := time.Now()
	entry, cached, err := f.transport.resolver.lookup(ctx, f.request.URL.Hostname(), subnet, kind, f.generation)
	f.stats.queries++
	f.stats.lookupTime += time.Since(before)
	if cached {
		f.stats.hits++
	}
	if err != nil {
		f.stats.lookupErr = err
	}
	f.stats.answers += len(entry.addresses)
	return entry, cached
}

func (f *fallbackRequest) tryAddress(ctx context.Context, route cdnRoute) (*http.Response, error) {
	if !f.active(ctx) {
		return nil, nil
	}
	if f.tried[route.address] {
		f.stats.duplicates++
		return nil, nil
	}
	f.tried[route.address] = true
	f.stats.attempts++
	var connected atomic.Bool
	candidate := f.request
	if !f.safeRetry {
		trace := &httptrace.ClientTrace{GotConn: func(httptrace.GotConnInfo) { connected.Store(true) }}
		candidate = candidate.WithContext(httptrace.WithClientTrace(candidate.Context(), trace))
	}
	deadline, _ := ctx.Deadline()
	remaining := time.Until(deadline)
	limit := min(4*time.Second, remaining)
	if f.stats.attempts == 1 {
		limit = min(limit, remaining/2)
	}
	res, err := boundedRoundTrip(candidate, limit, func(r *http.Request) (*http.Response, error) {
		return f.transport.roundTripAddress(r, f.proxy, f.key, route.address, f.generation)
	})
	f.stats.lastErr = err
	if err == nil {
		f.transport.rememberRoute(f.key, route, f.generation)
		res.Request = f.request
		return res, nil
	}
	if cause := f.request.Context().Err(); cause != nil {
		return nil, cause
	}
	f.transport.invalidateRoute(f.key, route.address, f.generation)
	if !f.safeRetry && (connected.Load() || !isPreConnectTransportError(err)) {
		return nil, err
	}
	return nil, nil
}

func (f *fallbackRequest) trySubnet(ctx context.Context, subnet string) (*http.Response, error) {
	deadline, _ := ctx.Deadline()
	lookup4, cancel4 := context.WithTimeout(ctx, time.Until(deadline)/2)
	v4, hit4 := f.addresses(lookup4, subnet, "A")
	cancel4()
	if len(v4.addresses) > 0 {
		if res, err := f.tryAddress(ctx, cdnRoute{v4.addresses[0], v4.expires}); res != nil || err != nil {
			return res, err
		}
	}
	var v6 dnsCacheEntry
	var hit6 bool
	if f.active(ctx) {
		lookup6 := ctx
		if len(v4.addresses) > 1 || hit4 {
			var cancel context.CancelFunc
			lookup6, cancel = context.WithTimeout(ctx, min(750*time.Millisecond, time.Until(deadline)/3))
			defer cancel()
		}
		v6, hit6 = f.addresses(lookup6, subnet, "AAAA")
	}
	for i := 0; i < max(len(v6.addresses), len(v4.addresses)-1) && f.active(ctx); i++ {
		if i < len(v6.addresses) {
			if res, err := f.tryAddress(ctx, cdnRoute{v6.addresses[i], v6.expires}); res != nil || err != nil {
				return res, err
			}
		}
		if i+1 < len(v4.addresses) {
			if res, err := f.tryAddress(ctx, cdnRoute{v4.addresses[i+1], v4.expires}); res != nil || err != nil {
				return res, err
			}
		}
	}
	if f.request.Context().Err() != nil || f.generation != f.transport.resolver.generation.Load() {
		return nil, nil
	}
	host := f.request.URL.Hostname()
	if hit4 {
		f.transport.resolver.discard(ctx, host, subnet, "A", v4)
	}
	if hit6 {
		f.transport.resolver.discard(ctx, host, subnet, "AAAA", v6)
	}
	if !f.active(ctx) || (!hit4 && !hit6) || f.stats.refreshes != 0 || len(f.transport.resolver.endpoints) == 0 {
		return nil, nil
	}
	f.stats.refreshes++
	kind := "A"
	if !hit4 {
		kind = "AAAA"
	}
	fresh, _ := f.addresses(ctx, subnet, kind)
	for _, address := range fresh.addresses {
		if !f.active(ctx) {
			break
		}
		if res, err := f.tryAddress(ctx, cdnRoute{address, fresh.expires}); res != nil || err != nil {
			return res, err
		}
	}
	return nil, nil
}

func (transport *cdnTransport) roundTripResolved(request *http.Request, proxyURL *url.URL, routeKey string, subnets []string, tried map[string]bool, initialErr error, generation uint64) (response *http.Response, err error) {
	started := time.Now()
	deadline := started.Add(10 * time.Second)
	if limit, ok := request.Context().Deadline(); ok && limit.Before(deadline) {
		deadline = limit
	}
	f := fallbackRequest{transport: transport, request: request, proxy: proxyURL, key: routeKey, generation: generation, tried: tried, safeRetry: safeHostnameRetry(request)}
	budget := time.Until(deadline)
	if f.safeRetry {
		budget -= min(2*time.Second, budget/4)
	}
	ctx, cancel := context.WithTimeout(request.Context(), budget)
	defer cancel()
	host := request.URL.Hostname()
	if transport.record != nil {
		defer func() {
			if errors.Is(request.Context().Err(), context.Canceled) {
				return
			}
			event := f.stats.event(initialErr, err, time.Since(started))
			event.Source, _ = request.Context().Value(proxySourceKey{}).(string)
			if response != nil {
				event.HTTPStatus = response.StatusCode
			}
			transport.record(event)
		}()
	}
	for _, subnet := range subnets {
		if !f.active(ctx) {
			break
		}
		if res, err := f.trySubnet(ctx, subnet); res != nil || err != nil {
			return res, err
		}
	}
	if cause := request.Context().Err(); cause != nil {
		return nil, cause
	}
	if generation != transport.resolver.generation.Load() {
		return nil, initialErr
	}
	if f.stats.attempts == 0 {
		if f.stats.answers == 0 && f.stats.lookupErr != nil {
			return nil, fmt.Errorf("资源 %s 连接失败: %w（备用 DNS 查询失败：%v）", host, PublicError(initialErr), PublicError(f.stats.lookupErr))
		}
		return nil, fmt.Errorf("资源 %s 连接失败: %w（备用 DNS 没有查到可再尝试的地址）", host, PublicError(initialErr))
	}
	if f.safeRetry && time.Now().Before(deadline) {
		f.stats.retried = true
		res, retryErr := boundedRoundTrip(request, time.Until(deadline), transport.base.RoundTrip)
		if retryErr == nil {
			return res, nil
		}
		if cause := request.Context().Err(); cause != nil {
			return nil, cause
		}
		return nil, fmt.Errorf("资源 %s 连接失败: %w（已尝试备用 DNS 地址，原始域名重试失败）", host, PublicError(retryErr))
	}
	return nil, fmt.Errorf("资源 %s 连接失败: %w（已尝试备用 DNS 地址）", host, PublicError(f.stats.lastErr))
}

func (transport *cdnTransport) rememberRoute(key string, route cdnRoute, generation uint64) {
	transport.mu.Lock()
	defer transport.mu.Unlock()
	if generation != transport.resolver.generation.Load() {
		return
	}
	if _, exists := transport.preferred[key]; !exists && len(transport.preferred) >= 128 {
		for old := range transport.preferred {
			delete(transport.preferred, old)
			break
		}
	}
	transport.preferred[key] = route
}

func boundedRoundTrip(request *http.Request, limit time.Duration, send func(*http.Request) (*http.Response, error)) (*http.Response, error) {
	if err := request.Context().Err(); err != nil {
		return nil, err
	}
	if limit <= 0 {
		return nil, context.DeadlineExceeded
	}
	ctx, cancel := context.WithCancelCause(request.Context())
	timer := time.AfterFunc(limit, func() { cancel(context.DeadlineExceeded) })
	response, err := send(request.WithContext(ctx))
	if !timer.Stop() {
		cancel(context.DeadlineExceeded)
		if response != nil {
			response.Body.Close()
		}
		return nil, context.DeadlineExceeded
	}
	if err != nil {
		cancel(err)
		return nil, err
	}
	response.Request = request
	response.Body = &limitedResponseBody{ReadCloser: response.Body, release: func() { cancel(nil) }}
	return response, nil
}

var errNetworkChanged = errors.New("网络已切换")
