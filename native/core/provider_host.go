package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
)

type TextRequest struct {
	URL       string
	Referer   string
	UserAgent string
	Cookie    string
	NoCache   bool
	Body      []byte
	Mirrors   []string
}

type TextResponse struct {
	Body string
	URL  string
}

type HTTPRequest struct {
	Label   string
	Method  string
	URL     string
	Header  map[string]string
	Body    []byte
	Limit   int64
	Timeout time.Duration

	AcceptJSONStatus  []int
	FollowRedirects   bool
	NoRedirect        bool
	AnyStatus         bool
	Direct            bool
	PublicNetworkOnly bool
	Ticket            uint64
	ValidateRedirect  func(*http.Request, []*http.Request) error
}

type HTTPResponse struct {
	Status    int
	Header    map[string][]string
	Body      []byte
	URL       string
	Blocked   bool
	Oversized bool
}

func (d *Downloader) ResolveRedirect(ctx context.Context, raw string) (string, error) {
	if !IsProviderHTTPMediaURL(raw) {
		return "", errors.New("请求地址无效")
	}
	client := *d.directClient()
	client.Timeout = 8 * time.Second
	client.Jar = nil
	client.CheckRedirect = func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	}
	current := raw
	for hop := 0; hop < 5; hop++ {
		request, err := http.NewRequestWithContext(ctx, http.MethodHead, current, nil)
		if err != nil {
			return "", err
		}
		request.Header.Set("User-Agent", UserAgent)
		response, err := client.Do(request)
		if err != nil {
			if response != nil && response.Body != nil {
				response.Body.Close()
			}
			if shouldResetOnTransportError(ctx, err) {
				d.resetClientConnections(&client)
			}
			return "", err
		}
		_, _ = io.Copy(io.Discard, io.LimitReader(response.Body, 4096))
		response.Body.Close()
		switch response.StatusCode {
		case http.StatusMovedPermanently, http.StatusFound, http.StatusSeeOther, http.StatusTemporaryRedirect, http.StatusPermanentRedirect:
			location := strings.TrimSpace(response.Header.Get("Location"))
			if location == "" {
				return "", errors.New("重定向缺少目标地址")
			}
			next, err := request.URL.Parse(location)
			if err != nil || !IsProviderHTTPMediaURL(next.String()) {
				return "", errors.New("重定向目标地址无效")
			}
			target := next.String()
			if !strings.EqualFold(next.Host, request.URL.Host) {
				return target, nil
			}
			current = target
		default:
			if response.StatusCode >= 200 && response.StatusCode < 300 {
				return current, nil
			}
			return "", fmt.Errorf("HTTP %d", response.StatusCode)
		}
	}
	return "", errors.New("重定向次数过多")
}

type PlaylistError struct{ Body []byte }

func (*PlaylistError) Error() string {
	return "站源未返回有效的播放列表，链接可能已失效"
}

type Host interface {
	Reserve(ctx context.Context, address, lane string) (ticket uint64, err error)
	Retries() int
	MaxPages() int
	Fetch(ctx context.Context, request HTTPRequest) (HTTPResponse, error)
	ResolveRedirect(ctx context.Context, raw string) (string, error)
	BaseURL(source string) string
	PreferredSite(source string) string
	RememberSite(source, site string)
	FetchText(ctx context.Context, request TextRequest) (TextResponse, error)
	FetchPlaylist(ctx context.Context, address, referer string, credentials *MediaCredentials, transform MediaTransform) (playlist, finalURL string, err error)
	LoadState(name string) ([]byte, error)
	SaveState(name string, data []byte) error
	PrepareWebMedia(ctx context.Context, media ProviderMedia, sourceName string) (ProviderMedia, error)
	FinishMedia(ctx context.Context, media ProviderMedia, source string) (ProviderMedia, error)
}

func (d *Downloader) FetchText(ctx context.Context, request TextRequest) (TextResponse, error) {
	responses := &playbackResponseURLs{}
	ctx = context.WithValue(ctx, playbackResponseURLsKey{}, responses)
	if request.UserAgent != "" {
		ctx = context.WithValue(ctx, providerTextUserAgentKey{}, request.UserAgent)
	}
	if request.Cookie != "" {
		ctx = context.WithValue(ctx, providerTextCookieKey{}, request.Cookie)
	}
	if request.NoCache {
		ctx = context.WithValue(ctx, providerTextNoCacheKey{}, true)
	}
	if len(request.Mirrors) > 0 {
		ctx = context.WithValue(ctx, providerTextMirrorsKey{}, request.Mirrors)
	}
	body, err := d.fetchProviderRequest(ctx, request.URL, request.Referer, request.Body)
	if err != nil {
		return TextResponse{}, err
	}
	address := request.URL
	if actual, found := responses.values.Load(request.URL); found {
		address = actual.(string)
	}
	return TextResponse{Body: body, URL: address}, nil
}

func (d *Downloader) PrepareWebMedia(ctx context.Context, media ProviderMedia, sourceName string) (ProviderMedia, error) {
	return d.prepareWebProviderMedia(ctx, media, sourceName)
}

func (d *Downloader) FinishMedia(ctx context.Context, media ProviderMedia, source string) (ProviderMedia, error) {
	return d.finishProviderMedia(ctx, media, source)
}

func (d *Downloader) FetchPlaylist(ctx context.Context, address, referer string, credentials *MediaCredentials, transform MediaTransform) (string, string, error) {
	if credentials != nil {
		ctx = providerMediaContext(ctx, credentials)
	}
	return d.fetchMediaPlaylist(ctx, address, referer, transform.Playlist)
}

func (d *Downloader) Fetch(ctx context.Context, input HTTPRequest) (HTTPResponse, error) {
	if input.Ticket != 0 {
		release, reserved := d.takeReservation(input.Ticket)
		if !reserved {
			return HTTPResponse{}, errors.New("站源请求名额已失效")
		}
		defer release()
	}
	limit, timeout := input.Limit, input.Timeout
	if limit <= 0 {
		limit = 4 << 20
	}
	if background, _ := ctx.Value(BackgroundCatalogKey{}).(bool); background && (timeout <= 0 || timeout > 8*time.Second) {
		timeout = 8 * time.Second
	}
	if timeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, timeout)
		defer cancel()
	}
	if input.PublicNetworkOnly {
		ctx = withPublicNetworkOnly(ctx)
	}
	var payload io.Reader
	if input.Body != nil {
		payload = bytes.NewReader(input.Body)
	}
	request, err := http.NewRequestWithContext(ctx, input.Method, input.URL, payload)
	if err != nil {
		return HTTPResponse{}, fmt.Errorf("无法创建%s请求", input.Label)
	}
	for name, value := range input.Header {
		request.Header.Set(name, value)
	}
	if input.Ticket == 0 && d.limiter != nil {
		release, err := d.limiter.acquire(ctx, request)
		if err != nil {
			return HTTPResponse{}, err
		}
		defer release()
	}
	base := d.client
	if input.Direct {
		base = d.directClient()
	}
	transport := *base
	switch {
	case input.NoRedirect:
		transport.Jar = nil
		transport.CheckRedirect = func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		}
	case !input.FollowRedirects:
		origin := ProviderMediaOrigin(request.URL)
		transport.Jar = nil
		previousRedirect := transport.CheckRedirect
		transport.CheckRedirect = func(next *http.Request, via []*http.Request) error {
			if len(via) >= 5 || ProviderMediaOrigin(next.URL) != origin {
				return fmt.Errorf("%s接口重定向地址异常", input.Label)
			}
			if previousRedirect != nil {
				return previousRedirect(next, via)
			}
			return nil
		}
	case input.ValidateRedirect != nil:
		previousRedirect := transport.CheckRedirect
		transport.CheckRedirect = func(next *http.Request, via []*http.Request) error {
			stripSensitiveCrossHostHeaders(next, via)
			if err := input.ValidateRedirect(next, via); err != nil {
				return err
			}
			if previousRedirect != nil {
				return previousRedirect(next, via)
			}
			return nil
		}
	}
	response, err := transport.Do(request)
	if err != nil {
		if shouldResetOnTransportError(ctx, err) {
			d.resetClientConnections(base)
		}
		return HTTPResponse{}, fmt.Errorf("%s连接失败：%w", input.Label, PublicError(err))
	}
	defer response.Body.Close()
	data, readErr := io.ReadAll(io.LimitReader(response.Body, limit+1))
	if readErr != nil && shouldResetOnTransportError(ctx, readErr) {
		d.resetClientConnections(base)
	}
	oversized := readErr != nil || int64(len(data)) > limit
	blocked := catalogResponseBlockReason(response, data) != ""
	result := HTTPResponse{Status: response.StatusCode, Header: response.Header.Clone(), Blocked: blocked, URL: request.URL.String()}
	if response.Request != nil && response.Request.URL != nil {
		result.URL = response.Request.URL.String()
	}
	if !oversized {
		result.Body = data
	}
	if slices.Contains(input.AcceptJSONStatus, response.StatusCode) && !oversized && !blocked && json.Valid(data) {
		return result, nil
	}
	if d.limiter != nil {
		d.limiter.observe(request, response)
	}
	isRedirect := input.NoRedirect && response.StatusCode >= 300 && response.StatusCode < 400
	if !input.AnyStatus && !isRedirect && (response.StatusCode < 200 || response.StatusCode >= 300 || blocked) {
		return result, d.catalogResponseError(request, response, data)
	}
	if oversized {
		return HTTPResponse{Oversized: true}, fmt.Errorf("%s返回的数据过大或读取失败", input.Label)
	}
	return result, nil
}

func (d *Downloader) statePath(name string) (string, error) {
	if name == "" || name == "." || name == ".." || name != filepath.Base(name) {
		return "", errors.New("站源状态名无效")
	}
	return filepath.Join(d.cfg.dataDir, name), nil
}

func (d *Downloader) LoadState(name string) ([]byte, error) {
	path, err := d.statePath(name)
	if err != nil {
		return nil, err
	}
	if d.cfg.dataDir == "" {
		return nil, nil
	}
	file, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return io.ReadAll(io.LimitReader(file, 1<<20))
}

func (d *Downloader) SaveState(name string, data []byte) error {
	path, err := d.statePath(name)
	if err != nil {
		return err
	}
	if d.cfg.dataDir == "" {
		return errors.New("应用数据目录无效")
	}
	if len(data) == 0 {
		if err := os.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		return nil
	}
	if err := os.MkdirAll(d.cfg.dataDir, 0o700); err != nil {
		return err
	}
	return nativeDownloadWrite(path, data)
}

type reservation struct {
	release func()
	timer   *time.Timer
	stop    func() bool
}

func (d *Downloader) directClient() *http.Client {
	d.directMu.Lock()
	defer d.directMu.Unlock()
	if d.direct != nil {
		return d.direct
	}
	if d.client != nil && d.client.Transport != nil {
		if _, production := d.client.Transport.(*huangguoBrowserTransport); !production {
			d.direct = &http.Client{Transport: d.client.Transport, Timeout: 45 * time.Second}
			return d.direct
		}
	}
	var proxy func(*http.Request) (*url.URL, error)
	if d.proxyRouter != nil {
		proxy = d.proxyRouter.proxy
	}
	transport := newCoreTransport(proxy, d.cfg.InsecureTLS)
	d.direct = &http.Client{
		Transport: transport,
		Timeout:   45 * time.Second,
		CheckRedirect: func(request *http.Request, via []*http.Request) error {
			if len(via) >= 10 {
				return errors.New("站源接口重定向次数过多")
			}
			return nil
		},
	}
	return d.direct
}

const ProviderMaxBodyBytes = 20 * 1024 * 1024

const ProviderTimeout = 12 * time.Second

const reservationLifetime = time.Minute

func (d *Downloader) Retries() int { return d.cfg.Retries }

func (d *Downloader) MaxPages() int { return d.cfg.MaxPagesPerSort }

func (d *Downloader) Reserve(ctx context.Context, address, lane string) (uint64, error) {
	release := func() {}
	if lane != "" {
		ctx = context.WithValue(ctx, requestLaneKey{}, lane)
	}
	if d.limiter != nil {
		request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
		if err != nil {
			return 0, err
		}
		if release, err = d.limiter.acquire(ctx, request); err != nil {
			return 0, err
		}
	}
	d.reserveMu.Lock()
	d.reserveNext++
	ticket := d.reserveNext
	if d.reservations == nil {
		d.reservations = map[uint64]reservation{}
	}
	d.reservations[ticket] = reservation{release: release}
	d.reserveMu.Unlock()

	expire := func() {
		d.ReleaseReservation(ticket)
	}
	timer := time.AfterFunc(reservationLifetime, expire)
	stop := context.AfterFunc(ctx, expire)

	d.reserveMu.Lock()
	if current, exists := d.reservations[ticket]; exists {
		current.timer = timer
		current.stop = stop
		d.reservations[ticket] = current
	} else {
		timer.Stop()
		stop()
	}
	d.reserveMu.Unlock()
	return ticket, nil
}

func (d *Downloader) ReleaseReservation(ticket uint64) {
	if ticket == 0 {
		return
	}
	if release, reserved := d.takeReservation(ticket); reserved {
		release()
	}
}

func (d *Downloader) takeReservation(ticket uint64) (func(), bool) {
	d.reserveMu.Lock()
	entry, reserved := d.reservations[ticket]
	delete(d.reservations, ticket)
	d.reserveMu.Unlock()
	if !reserved {
		return nil, false
	}
	if entry.timer != nil {
		entry.timer.Stop()
	}
	if entry.stop != nil {
		entry.stop()
	}
	return entry.release, true
}

func (d *Downloader) siteKey(source string) string {
	if !strings.Contains(source, "|") {
		if p, ok := d.provider(source); ok {
			return providerStateKey(p)
		}
	}
	return source
}

func (d *Downloader) PreferredSite(source string) string {
	source = d.siteKey(source)
	d.providerMu.Lock()
	defer d.providerMu.Unlock()
	return d.providerHosts[source]
}

func (d *Downloader) RememberSite(source, site string) {
	source = d.siteKey(source)
	d.providerMu.Lock()
	defer d.providerMu.Unlock()
	if site == "" {
		delete(d.providerHosts, source)
		return
	}
	if d.providerHosts == nil {
		d.providerHosts = map[string]string{}
	}
	d.providerHosts[source] = site
}

func (d *Downloader) BaseURL(source string) string { return d.providerBaseURL(source) }
