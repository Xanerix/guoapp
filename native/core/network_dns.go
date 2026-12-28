package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const dnsAlternateSubnet = "8.8.8.0/24"

type dnsCacheEntry struct {
	addresses []string
	expires   time.Time
}

type dnsLookup struct {
	canceled bool
	done     chan struct{}
	entry    dnsCacheEntry
	err      error
}

type dnsResolver struct {
	generation   atomic.Uint64
	client       *http.Client
	mu           sync.Mutex
	cache        map[string]dnsCacheEntry
	inFlight     map[string]*dnsLookup
	endpoints    []string
	preferredIdx int
}

func newDNSResolver(transport *http.Transport) *dnsResolver {
	lookupTransport := transport.Clone()
	lookupTransport.TLSClientConfig = nil
	lookupTransport.ResponseHeaderTimeout = 4 * time.Second
	return &dnsResolver{
		client: &http.Client{Transport: lookupTransport, Timeout: 4 * time.Second},
		cache:  map[string]dnsCacheEntry{}, inFlight: map[string]*dnsLookup{},
		endpoints: []string{
			"https://dns.alidns.com/resolve",
			"https://223.5.5.5/resolve",
			"https://dns.google/resolve",
			"https://8.8.8.8/resolve",
		},
	}
}

func (resolver *dnsResolver) reset() {
	if resolver == nil {
		return
	}
	if resolver.client != nil {
		resolver.client.CloseIdleConnections()
	}
	resolver.mu.Lock()
	resolver.generation.Add(1)
	resolver.cache = map[string]dnsCacheEntry{}
	resolver.inFlight = map[string]*dnsLookup{}
	resolver.preferredIdx = 0
	resolver.mu.Unlock()
}

func dnsCacheKey(ctx context.Context, host, subnet, kind string) string {
	key := strings.ToLower(host) + "|" + subnet
	if kind != "A" {
		key += "|" + kind
	}
	if source, _ := ctx.Value(proxySourceKey{}).(string); source != "" {
		key += "|source=" + source
	}
	return key
}

func (resolver *dnsResolver) lookup(ctx context.Context, host, subnet, kind string, generation uint64) (dnsCacheEntry, bool, error) {
	key := dnsCacheKey(ctx, host, subnet, kind)
	for {
		if err := ctx.Err(); err != nil {
			return dnsCacheEntry{}, false, err
		}
		resolver.mu.Lock()
		if generation != resolver.generation.Load() {
			resolver.mu.Unlock()
			return dnsCacheEntry{}, false, errNetworkChanged
		}
		if entry, ok := resolver.cache[key]; ok {
			if time.Now().Before(entry.expires) {
				resolver.mu.Unlock()
				return entry, true, nil
			}
			delete(resolver.cache, key)
		}
		if pending := resolver.inFlight[key]; pending != nil {
			resolver.mu.Unlock()
			select {
			case <-pending.done:
				if ctx.Err() != nil {
					return dnsCacheEntry{}, false, ctx.Err()
				}
				if pending.canceled {
					continue
				}
				return pending.entry, false, pending.err
			case <-ctx.Done():
				return dnsCacheEntry{}, false, ctx.Err()
			}
		}
		pending := &dnsLookup{done: make(chan struct{})}
		resolver.inFlight[key] = pending
		start := resolver.preferredIdx
		resolver.mu.Unlock()
		entry, idx, err := resolver.query(ctx, host, subnet, kind, start)
		resolver.mu.Lock()
		if resolver.inFlight[key] == pending {
			delete(resolver.inFlight, key)
			if err == nil && ctx.Err() == nil {
				if len(resolver.cache) >= 256 {
					for old := range resolver.cache {
						delete(resolver.cache, old)
						break
					}
				}
				resolver.cache[key] = entry
				resolver.preferredIdx = idx
			}
		}
		pending.entry, pending.err, pending.canceled = entry, err, ctx.Err() != nil
		close(pending.done)
		resolver.mu.Unlock()
		return entry, false, err
	}
}

func (resolver *dnsResolver) discard(ctx context.Context, host, subnet, kind string, entry dnsCacheEntry) {
	key := dnsCacheKey(ctx, host, subnet, kind)
	resolver.mu.Lock()
	if cached, ok := resolver.cache[key]; ok && cached.expires == entry.expires {
		delete(resolver.cache, key)
	}
	resolver.mu.Unlock()
}

func (resolver *dnsResolver) queryEndpoint(ctx context.Context, endpoint, host, subnet, kind string) (dnsCacheEntry, error) {
	lookupURL, err := url.Parse(endpoint)
	if err != nil {
		return dnsCacheEntry{}, err
	}
	query := lookupURL.Query()
	query.Set("name", host)
	query.Set("type", kind)
	if subnet != "" {
		query.Set("edns_client_subnet", subnet)
	}
	lookupURL.RawQuery = query.Encode()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, lookupURL.String(), nil)
	if err != nil {
		return dnsCacheEntry{}, err
	}
	request.Header.Set("Accept", "application/dns-json")
	response, err := resolver.client.Do(request)
	if err != nil {
		return dnsCacheEntry{}, PublicError(err)
	}
	var payload struct {
		Status int `json:"Status"`
		Answer []struct {
			Type int    `json:"type"`
			TTL  int    `json:"TTL"`
			Data string `json:"data"`
		} `json:"Answer"`
	}
	err = json.NewDecoder(io.LimitReader(response.Body, 65536)).Decode(&payload)
	response.Body.Close()
	if response.StatusCode != http.StatusOK || err != nil || payload.Status != 0 {
		return dnsCacheEntry{}, errors.New("DoH 服务没有返回有效 DNS 记录")
	}
	entry := dnsCacheEntry{}
	ttl := 300
	var addressErr error
	recordType := 1
	if kind == "AAAA" {
		recordType = 28
	}
	for _, answer := range payload.Answer {
		if answer.Type != recordType {
			continue
		}
		address := net.ParseIP(answer.Data)
		if address == nil || (address.To4() != nil) != (recordType == 1) {
			addressErr = errors.New("DoH 返回无效地址")
			break
		}
		entry.addresses = append(entry.addresses, address.String())
		ttl = min(ttl, answer.TTL)
	}
	if addressErr == nil {
		addressErr = validateCDNAddresses(entry.addresses)
	}
	if addressErr != nil {
		return dnsCacheEntry{}, fmt.Errorf("DoH 未返回可用公网地址：%w", addressErr)
	}
	if ttl < 1 {
		ttl = 1
	}
	entry.expires = time.Now().Add(time.Duration(ttl) * time.Second)
	return entry, nil
}

func (resolver *dnsResolver) query(ctx context.Context, host, subnet, kind string, startIdx int) (dnsCacheEntry, int, error) {
	count := len(resolver.endpoints)
	if count == 1 {
		entry, err := resolver.queryEndpoint(ctx, resolver.endpoints[0], host, subnet, kind)
		return entry, 0, err
	}
	if count == 0 {
		return dnsCacheEntry{}, 0, errors.New("DoH 未返回公网地址")
	}
	if startIdx < 0 || startIdx >= count {
		startIdx = 0
	}
	type outcome struct {
		idx   int
		entry dnsCacheEntry
		err   error
	}
	race, cancel := context.WithCancel(ctx)
	defer cancel()
	results := make(chan outcome, count)
	launched, running := 0, 0
	const stagger = 350 * time.Millisecond
	timer := time.NewTimer(stagger)
	defer timer.Stop()
	launch := func() {
		idx := (startIdx + launched) % count
		launched++
		running++
		go func() {
			entry, err := resolver.queryEndpoint(race, resolver.endpoints[idx], host, subnet, kind)
			results <- outcome{idx, entry, err}
		}()
		if launched < count {
			timer.Reset(stagger)
		} else {
			timer.Stop()
		}
	}
	launch()
	for {
		select {
		case out := <-results:
			running--
			if out.err == nil {
				return out.entry, out.idx, nil
			}
			if running == 0 {
				if launched == count {
					return dnsCacheEntry{}, 0, out.err
				}
				launch()
			}
		case <-timer.C:
			if launched < count {
				launch()
			}
		case <-ctx.Done():
			return dnsCacheEntry{}, 0, ctx.Err()
		}
	}
}
