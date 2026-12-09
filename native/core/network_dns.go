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
	"sync"
	"sync/atomic"
	"time"
)

const dnsAlternateSubnet = "8.8.8.0/24"

type dnsCacheEntry struct {
	addresses []string
	expires   time.Time
}

type dnsResolver struct {
	client       *http.Client
	mu           sync.Mutex
	cache        map[string]dnsCacheEntry
	inFlight     map[string]chan struct{}
	endpoints    []string
	preferredIdx atomic.Int32
}

func newDNSResolver(transport *http.Transport) *dnsResolver {
	lookupTransport := transport.Clone()
	lookupTransport.TLSClientConfig = nil
	lookupTransport.ResponseHeaderTimeout = 4 * time.Second
	return &dnsResolver{
		client: &http.Client{Transport: lookupTransport, Timeout: 4 * time.Second},
		cache:  map[string]dnsCacheEntry{}, inFlight: map[string]chan struct{}{},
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
	resolver.cache = map[string]dnsCacheEntry{}
	resolver.mu.Unlock()
}

func (resolver *dnsResolver) lookupEntry(ctx context.Context, host, subnet string) (dnsCacheEntry, error) {
	cacheKey := host + "|" + subnet
	for {
		resolver.mu.Lock()
		if entry, found := resolver.cache[cacheKey]; found && time.Now().Before(entry.expires) {
			resolver.mu.Unlock()
			return entry, nil
		}
		if pending := resolver.inFlight[cacheKey]; pending != nil {
			resolver.mu.Unlock()
			select {
			case <-pending:
				continue
			case <-ctx.Done():
				return dnsCacheEntry{}, ctx.Err()
			}
		}
		resolver.inFlight[cacheKey] = make(chan struct{})
		resolver.mu.Unlock()
		break
	}
	entry, err := resolver.query(ctx, host, subnet)
	resolver.mu.Lock()
	if err == nil {
		resolver.cache[cacheKey] = entry
	}
	close(resolver.inFlight[cacheKey])
	delete(resolver.inFlight, cacheKey)
	resolver.mu.Unlock()
	return entry, err
}

func (resolver *dnsResolver) queryEndpoint(ctx context.Context, endpoint, host, subnet string) (dnsCacheEntry, error) {
	lookupURL, err := url.Parse(endpoint)
	if err != nil {
		return dnsCacheEntry{}, err
	}
	query := lookupURL.Query()
	query.Set("name", host)
	query.Set("type", "A")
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
	for _, answer := range payload.Answer {
		if answer.Type != 1 {
			continue
		}
		address := net.ParseIP(answer.Data)
		if address == nil || address.To4() == nil {
			addressErr = errors.New("DoH 返回无效 IPv4 地址")
			break
		}
		entry.addresses = append(entry.addresses, address.String())
		if answer.TTL < ttl {
			ttl = answer.TTL
		}
	}
	if addressErr == nil {
		addressErr = validateCDNAddresses(entry.addresses)
	}
	if addressErr != nil {
		return dnsCacheEntry{}, fmt.Errorf("DoH 未返回可用公网 IPv4 地址：%w", addressErr)
	}
	if ttl < 1 {
		ttl = 1
	}
	entry.expires = time.Now().Add(time.Duration(ttl) * time.Second)
	return entry, nil
}

func (resolver *dnsResolver) query(ctx context.Context, host, subnet string) (dnsCacheEntry, error) {
	endpoints := resolver.endpoints
	count := len(endpoints)
	if count == 0 {
		return dnsCacheEntry{}, errors.New("DoH 未返回公网 IPv4 地址")
	}
	if count == 1 {
		return resolver.queryEndpoint(ctx, endpoints[0], host, subnet)
	}
	startIdx := int(resolver.preferredIdx.Load())
	if startIdx < 0 || startIdx >= count {
		startIdx = 0
	}
	type dohOutcome struct {
		idx   int
		entry dnsCacheEntry
		err   error
	}
	raceCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	results := make(chan dohOutcome, count)
	launch := func(idx int) {
		endpoint := endpoints[idx]
		go func() {
			entry, err := resolver.queryEndpoint(raceCtx, endpoint, host, subnet)
			results <- dohOutcome{idx: idx, entry: entry, err: err}
		}()
	}
	launched := 0
	completed := 0
	lastErr := errors.New("DoH 未返回公网 IPv4 地址")
	launch(startIdx)
	launched = 1
	timer := time.NewTimer(350 * time.Millisecond)
	defer timer.Stop()
	for completed < count {
		if launched < count {
			select {
			case out := <-results:
				completed++
				if out.err == nil {
					resolver.preferredIdx.Store(int32(out.idx))
					return out.entry, nil
				}
				lastErr = out.err
				if completed == launched {
					launch((startIdx + launched) % count)
					launched++
					if !timer.Stop() {
						select {
						case <-timer.C:
						default:
						}
					}
					timer.Reset(350 * time.Millisecond)
				}
			case <-timer.C:
				launch((startIdx + launched) % count)
				launched++
				if launched < count {
					timer.Reset(350 * time.Millisecond)
				}
			case <-ctx.Done():
				return dnsCacheEntry{}, ctx.Err()
			}
		} else {
			select {
			case out := <-results:
				completed++
				if out.err == nil {
					resolver.preferredIdx.Store(int32(out.idx))
					return out.entry, nil
				}
				lastErr = out.err
			case <-ctx.Done():
				return dnsCacheEntry{}, ctx.Err()
			}
		}
	}
	return dnsCacheEntry{}, lastErr
}
