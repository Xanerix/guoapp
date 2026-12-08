package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const nativeCoverMaxBytes = 20 << 20
const nativeCoverCacheBytes = 256 << 20
const nativeCoverCacheEntries = 2000
const nativeCoverMemoryBytes = 32 << 20
const nativeCoverMemoryEntries = 128
const nativeCoverTTL = 30 * 24 * time.Hour

type nativeCoverEntry struct {
	size      int64
	updatedAt time.Time
	usedAt    time.Time
	heic      bool
	heicKnown bool
}

type nativeCoverCall struct {
	done chan struct{}
	path string
	err  error
}

type nativeMemoryCover struct {
	data   []byte
	usedAt time.Time
}

type nativeMemoryCoverCall struct {
	done chan struct{}
	data []byte
	err  error
}

type nativeCoverCache struct {
	directory     string
	downloader    *Downloader
	mu            sync.Mutex
	scanMu        sync.Mutex
	scanned       bool
	dirReady      bool
	entries       map[string]nativeCoverEntry
	pending       map[string]*nativeCoverCall
	memory        map[string]nativeMemoryCover
	memoryPending map[string]*nativeMemoryCoverCall
	memorySize    int64
	slots         chan struct{}
	repairSlots   chan struct{}
	repairs       map[string]*nativeCoverRepair
	size          int64
	limit         int64
}

func newNativeCoverCache(directory string, downloader *Downloader) *nativeCoverCache {
	return &nativeCoverCache{
		directory: filepath.Join(directory, "covers-v1"), downloader: downloader,
		entries: map[string]nativeCoverEntry{}, pending: map[string]*nativeCoverCall{},
		memory: map[string]nativeMemoryCover{}, memoryPending: map[string]*nativeMemoryCoverCall{},
		slots: make(chan struct{}, 8), limit: nativeCoverCacheBytes,
		repairSlots: make(chan struct{}, 2), repairs: map[string]*nativeCoverRepair{},
	}
}

func (cache *nativeCoverCache) scan() {
	cache.scanMu.Lock()
	defer cache.scanMu.Unlock()
	cache.mu.Lock()
	if cache.scanned {
		cache.mu.Unlock()
		return
	}
	cache.mu.Unlock()
	files, err := os.ReadDir(cache.directory)
	if err != nil {
		cache.mu.Lock()
		cache.scanned = true
		cache.mu.Unlock()
		return
	}
	scanned := make(map[string]nativeCoverEntry, len(files))
	for _, file := range files {
		if strings.HasPrefix(file.Name(), ".decode-") && !file.IsDir() {
			if info, err := file.Info(); err == nil && time.Since(info.ModTime()) > time.Hour {
				_ = os.Remove(filepath.Join(cache.directory, file.Name()))
			}
			continue
		}
		key, valid := strings.CutSuffix(file.Name(), ".img")
		if !valid || len(key) != 64 || file.IsDir() {
			continue
		}
		if _, err := hex.DecodeString(key); err != nil {
			continue
		}
		info, err := file.Info()
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > nativeCoverMaxBytes {
			continue
		}
		scanned[key] = nativeCoverEntry{size: info.Size(), updatedAt: info.ModTime(), usedAt: info.ModTime()}
	}
	cache.mu.Lock()
	if !cache.scanned {
		cache.dirReady = true
		for key, entry := range scanned {
			if _, exists := cache.entries[key]; !exists {
				cache.entries[key] = entry
				cache.size += entry.size
			}
		}
		cache.scanned = true
	}
	evicted := cache.collectPruneLocked("")
	cache.mu.Unlock()
	cache.removeFiles(evicted)
}

func probeHEICFile(filePath string) (bool, error) {
	file, err := os.Open(filePath)
	if err != nil {
		return false, err
	}
	var header [256]byte
	count, err := file.Read(header[:])
	_ = file.Close()
	if err != nil && !errors.Is(err, io.EOF) {
		return false, err
	}
	return isHEICImage(header[:count]), nil
}

func (cache *nativeCoverCache) isHEIC(key, filePath string) (bool, error) {
	cache.mu.Lock()
	if entry, found := cache.entries[key]; found && entry.heicKnown {
		heic := entry.heic
		cache.mu.Unlock()
		return heic, nil
	}
	cache.mu.Unlock()
	heic, err := probeHEICFile(filePath)
	if err != nil {
		return false, err
	}
	cache.mu.Lock()
	if entry, found := cache.entries[key]; found {
		entry.heic = heic
		entry.heicKnown = true
		cache.entries[key] = entry
	}
	cache.mu.Unlock()
	return heic, nil
}

func (cache *nativeCoverCache) coverKey(drama LibraryDrama) (string, string, string, bool) {
	if drama.Cover == "" {
		return "", "", "", false
	}
	cover := cache.downloader.repairCover(drama)
	address, err := url.Parse(cover)
	if err != nil || !ValidNativeCoverURL(address) {
		return "", "", "", false
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	referer := nativeCoverReferer(cache.downloader, source, cover)
	digest := sha256.Sum256([]byte(source + "\x00" + cover + "\x00" + referer))
	return hex.EncodeToString(digest[:]), cover, referer, true
}

func (cache *nativeCoverCache) cachedPaths(dramas []LibraryDrama) map[string]string {
	if cache == nil || cache.downloader == nil || len(dramas) == 0 {
		return nil
	}
	now := time.Now()
	var result map[string]string
	for _, drama := range dramas {
		if drama.ID == "" || drama.Cover == "" {
			continue
		}
		source := canonicalProviderSource(drama.Source)
		if source == "" {
			source = SourceFromDramaID(drama.ID)
		}
		if cache.downloader.isIncognito(source) {
			continue
		}
		originalCover := drama.Cover
		cache.mu.Lock()
		if repair := cache.repairs[drama.ID]; repair != nil && repair.address != "" {
			drama.Cover = repair.address
		}
		cache.mu.Unlock()
		key, _, _, ok := cache.coverKey(drama)
		if !ok {
			continue
		}
		filePath := filepath.Join(cache.directory, key+".img")
		cache.mu.Lock()
		entry, found := cache.entries[key]
		scanned := cache.scanned
		cache.mu.Unlock()
		if !found {
			if scanned {
				continue
			}
			info, err := os.Stat(filePath)
			if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > nativeCoverMaxBytes {
				continue
			}
			age := now.Sub(info.ModTime())
			if age < 0 || age >= nativeCoverTTL {
				continue
			}
			heic, err := probeHEICFile(filePath)
			if err != nil {
				continue
			}
			entry = nativeCoverEntry{
				size:      info.Size(),
				updatedAt: info.ModTime(),
				usedAt:    now,
				heic:      heic,
				heicKnown: true,
			}
			cache.mu.Lock()
			if existing, exists := cache.entries[key]; !exists {
				cache.entries[key] = entry
				cache.size += entry.size
			} else if !existing.heicKnown {
				existing.heic = heic
				existing.heicKnown = true
				cache.entries[key] = existing
			}
			cache.mu.Unlock()
			if heic {
				continue
			}
		} else {
			age := now.Sub(entry.updatedAt)
			if age < 0 || age >= nativeCoverTTL {
				continue
			}
			if !entry.heicKnown {
				heic, err := probeHEICFile(filePath)
				if err != nil {
					cache.mu.Lock()
					if current, still := cache.entries[key]; still {
						delete(cache.entries, key)
						cache.size -= current.size
					}
					cache.mu.Unlock()
					continue
				}
				entry.heic = heic
				entry.heicKnown = true
				cache.mu.Lock()
				if current, still := cache.entries[key]; still {
					current.heic = heic
					current.heicKnown = true
					current.usedAt = now
					cache.entries[key] = current
				}
				cache.mu.Unlock()
			} else if _, err := os.Stat(filePath); err != nil {
				cache.mu.Lock()
				if current, still := cache.entries[key]; still {
					delete(cache.entries, key)
					cache.size -= current.size
				}
				cache.mu.Unlock()
				continue
			}
			if entry.heic {
				continue
			}
		}
		if result == nil {
			result = make(map[string]string, min(len(dramas), 64))
		}
		result[drama.ID+"\x00"+originalCover] = filePath
	}
	return result
}

func nativeCoverReferer(downloader *Downloader, source, address string) string {
	if p, ok := downloader.provider(source); ok {
		if referer, ok := providerAs[CoverRefererProvider](p); ok {
			return referer.CoverReferer(address)
		}
	}
	return downloader.providerBaseURL(source) + "/"
}

func ValidNativeCoverURL(address *url.URL) bool {
	return address != nil && (address.Scheme == "https" || address.Scheme == "http") && address.Hostname() != "" && address.User == nil
}

func (cache *nativeCoverCache) loadAddress(ctx context.Context, drama LibraryDrama, force bool) (string, string, error) {
	drama.Cover = cache.downloader.repairCover(drama)
	address, err := url.Parse(drama.Cover)
	if err != nil || !ValidNativeCoverURL(address) {
		return "", "", errors.New("海报地址无效")
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	referer := nativeCoverReferer(cache.downloader, source, drama.Cover)
	digest := sha256.Sum256([]byte(source + "\x00" + drama.Cover + "\x00" + referer))
	key := hex.EncodeToString(digest[:])
	filePath := filepath.Join(cache.directory, key+".img")
	cache.mu.Lock()
	entry, found := cache.entries[key]
	scanned := cache.scanned
	cache.mu.Unlock()
	fallback := ""
	if found {
		if info, err := os.Stat(filePath); err == nil && info.Mode().IsRegular() && info.Size() == entry.size {
			now := time.Now()
			age := now.Sub(entry.updatedAt)
			cache.mu.Lock()
			if current, still := cache.entries[key]; still {
				current.usedAt = now
				cache.entries[key] = current
			}
			cache.mu.Unlock()
			if !force && age >= 0 && age < nativeCoverTTL {
				return filePath, key, nil
			}
			if !force {
				fallback = filePath
			}
		} else {
			cache.mu.Lock()
			if current, still := cache.entries[key]; still {
				delete(cache.entries, key)
				cache.size -= current.size
			}
			cache.mu.Unlock()
		}
	} else if !scanned {
		if info, err := os.Stat(filePath); err == nil && info.Mode().IsRegular() && info.Size() > 0 && info.Size() <= nativeCoverMaxBytes {
			now := time.Now()
			age := now.Sub(info.ModTime())
			cache.mu.Lock()
			if _, exists := cache.entries[key]; !exists {
				cache.entries[key] = nativeCoverEntry{size: info.Size(), updatedAt: info.ModTime(), usedAt: now}
				cache.size += info.Size()
			}
			cache.mu.Unlock()
			if !force && age >= 0 && age < nativeCoverTTL {
				return filePath, key, nil
			}
			if !force {
				fallback = filePath
			}
		}
	}
	cache.mu.Lock()
	call := cache.pending[key]
	if call == nil {
		if len(cache.pending) >= 256 {
			cache.mu.Unlock()
			return "", "", errors.New("海报正在加载，请稍后重试")
		}
		call = &nativeCoverCall{done: make(chan struct{})}
		cache.pending[key] = call
		go cache.fetch(key, drama, referer, fallback, call)
	}
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		return "", "", ctx.Err()
	case <-call.done:
		return call.path, key, call.err
	}
}

func (cache *nativeCoverCache) writeCoverFile(filePath string, data []byte) error {
	cache.mu.Lock()
	ready := cache.dirReady
	cache.mu.Unlock()
	if !ready {
		if err := os.MkdirAll(cache.directory, 0700); err != nil {
			return err
		}
		cache.mu.Lock()
		cache.dirReady = true
		cache.mu.Unlock()
	}
	temporary, err := os.CreateTemp(cache.directory, ".cover-write-*")
	if err != nil {
		if mkErr := os.MkdirAll(cache.directory, 0700); mkErr != nil {
			return mkErr
		}
		temporary, err = os.CreateTemp(cache.directory, ".cover-write-*")
		if err != nil {
			return err
		}
	}
	tempName := temporary.Name()
	_, writeErr := temporary.Write(data)
	closeErr := temporary.Close()
	if writeErr != nil {
		_ = os.Remove(tempName)
		return writeErr
	}
	if closeErr != nil {
		_ = os.Remove(tempName)
		return closeErr
	}
	if err := os.Rename(tempName, filePath); err != nil {
		_ = os.Remove(tempName)
		return err
	}
	return nil
}

func (cache *nativeCoverCache) fetch(key string, drama LibraryDrama, referer, fallback string, call *nativeCoverCall) {
	ctx, cancel := context.WithTimeout(withProxySource(context.Background(), drama.Source), 25*time.Second)
	defer cancel()
	var data []byte
	var err error
	select {
	case cache.slots <- struct{}{}:
		data, err = cache.download(ctx, drama.Cover, referer)
		<-cache.slots
	case <-ctx.Done():
		err = ctx.Err()
	}
	filePath := filepath.Join(cache.directory, key+".img")
	heic := false
	if err == nil {
		heic = isHEICImage(data)
		err = cache.writeCoverFile(filePath, data)
	}
	if err != nil && fallback != "" {
		if _, statErr := os.Stat(fallback); statErr == nil {
			call.path, err = fallback, nil
		}
	}
	var evicted []string
	cache.mu.Lock()
	if err == nil && call.path == "" {
		cache.size -= cache.entries[key].size
		now := time.Now()
		cache.entries[key] = nativeCoverEntry{
			size:      int64(len(data)),
			updatedAt: now,
			usedAt:    now,
			heic:      heic,
			heicKnown: true,
		}
		cache.size += int64(len(data))
		evicted = cache.collectPruneLocked(key)
		call.path = filePath
	}
	call.err = err
	delete(cache.pending, key)
	close(call.done)
	cache.mu.Unlock()
	cache.removeFiles(evicted)
	if err != nil {
		cache.downloader.recordDiagnostic(diagnosticEvent{Event: "cover_failed", Source: drama.Source, DramaID: drama.ID, Message: err.Error()})
	}
}

func (cache *nativeCoverCache) download(ctx context.Context, address, referer string) ([]byte, error) {
	request, err := http.NewRequestWithContext(context.WithValue(ctx, nativeCoverNetworkKey{}, true), http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", referer)
	request.Header.Set("Accept", "image/webp,image/jpeg,image/png,image/gif,*/*;q=0.5")
	request.Header.Set("Sec-Fetch-Mode", "no-cors")
	request.Header.Set("Sec-Fetch-Dest", "image")
	client := *cache.downloader.client
	client.CheckRedirect = func(request *http.Request, via []*http.Request) error {
		if len(via) >= 5 || !ValidNativeCoverURL(request.URL) {
			return errors.New("海报重定向地址无效")
		}
		request.Header.Set("Referer", referer)
		return nil
	}
	response, err := client.Do(request)
	if err != nil {
		if shouldResetOnTransportError(ctx, err) {
			cache.downloader.resetClientConnections(cache.downloader.client)
		}
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("海报请求失败：HTTP %d", response.StatusCode)
	}
	if response.ContentLength > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, nativeCoverMaxBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > nativeCoverMaxBytes {
		return nil, errors.New("海报文件过大")
	}
	data = nativeDecodeCover(data)
	if !nativeIsCoverImage(data) {
		return nil, errors.New("站源未返回有效海报")
	}
	return data, nil
}

func nativeDecodeCover(data []byte) []byte {
	if nativeIsCoverImage(data) {
		return data
	}
	if image, ok := nativeDecodeTextCover(data); ok {
		return image
	}
	encrypted := data
	if bytes.HasPrefix(encrypted, []byte("Salted__")) && len(encrypted) > 16 {
		encrypted = encrypted[16:]
	}
	if len(encrypted) > 0 {
		block, err := aes.NewCipher([]byte("f5d965df75336270"))
		if err == nil {
			plain := make([]byte, (len(encrypted)+aes.BlockSize-1)/aes.BlockSize*aes.BlockSize)
			copy(plain, encrypted)
			cipher.NewCBCDecrypter(block, []byte("97b60394abc2fbe1")).CryptBlocks(plain, plain)
			plain = plain[:len(encrypted)]
			if unpadded, err := Pkcs7Unpad(plain, aes.BlockSize); err == nil {
				plain = unpadded
			}
			if nativeIsCoverImage(plain) {
				return plain
			}
		}
	}
	plain := append([]byte(nil), data...)
	key := []byte("2019ysapp7527")
	for index := 0; index < min(100, len(plain)); index++ {
		plain[index] ^= key[index%len(key)]
	}
	if nativeIsCoverImage(plain) {
		return plain
	}
	if image, ok := nativeDecodeSingleByteXORCover(data); ok {
		return image
	}
	return data
}

func nativeDecodeSingleByteXORCover(data []byte) ([]byte, bool) {
	if len(data) <= 16 {
		return nil, false
	}
	key := data[0]
	payload := data[1:]
	var header [256]byte
	probeLen := min(len(header), len(payload))
	for index := 0; index < probeLen; index++ {
		header[index] = payload[index] ^ key
	}
	if !nativeIsCoverImage(header[:probeLen]) {
		return nil, false
	}
	plain := make([]byte, len(payload))
	copy(plain, header[:probeLen])
	for index := probeLen; index < len(payload); index++ {
		plain[index] = payload[index] ^ key
	}
	return plain, true
}

func nativeDecodeTextCover(data []byte) ([]byte, bool) {
	if len(data) < 16 {
		return nil, false
	}
	for index, char := range []byte("data:") {
		if data[index]^18 != char {
			return nil, false
		}
	}
	decoded := append([]byte(nil), data...)
	for index := 0; index < min(4096, len(decoded)); index++ {
		decoded[index] ^= 18
	}
	text := string(decoded)
	comma := strings.IndexByte(text, ',')
	if comma < 0 {
		return nil, false
	}
	header := strings.ToLower(text[:comma])
	if !strings.HasPrefix(header, "data:image/") || !strings.HasSuffix(header, ";base64") {
		return nil, false
	}
	payload := strings.Map(func(char rune) rune {
		switch char {
		case ' ', '\t', '\r', '\n':
			return -1
		}
		return char
	}, text[comma+1:])
	image, err := base64.StdEncoding.DecodeString(payload)
	if err != nil {
		image, err = base64.RawStdEncoding.DecodeString(payload)
	}
	if err != nil || !nativeIsCoverImage(image) {
		return nil, false
	}
	return image, true
}

func nativeIsCoverImage(data []byte) bool {
	if isHEICImage(data) {
		return true
	}
	if bytes.HasPrefix(data, []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}) ||
		bytes.HasPrefix(data, []byte{0xff, 0xd8, 0xff}) || bytes.HasPrefix(data, []byte("GIF87a")) || bytes.HasPrefix(data, []byte("GIF89a")) {
		return true
	}
	if len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" {
		return true
	}
	if len(data) >= 16 && string(data[4:8]) == "ftyp" {
		switch string(data[8:12]) {
		case "avif", "avis", "heic", "heix", "hevc", "hevx", "mif1":
			return true
		}
	}
	return false
}

func (cache *nativeCoverCache) collectPruneLocked(keep string) []string {
	if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
		return nil
	}
	keys := make([]string, 0, len(cache.entries))
	for key := range cache.entries {
		if key != keep {
			keys = append(keys, key)
		}
	}
	sort.Slice(keys, func(i, j int) bool { return cache.entries[keys[i]].usedAt.Before(cache.entries[keys[j]].usedAt) })
	var evicted []string
	for _, key := range keys {
		if cache.size <= cache.limit && len(cache.entries) <= nativeCoverCacheEntries {
			break
		}
		cache.size -= cache.entries[key].size
		delete(cache.entries, key)
		evicted = append(evicted, filepath.Join(cache.directory, key+".img"))
	}
	return evicted
}

func (cache *nativeCoverCache) removeFiles(paths []string) {
	for _, filePath := range paths {
		_ = os.Remove(filePath)
	}
}

func (cache *nativeCoverCache) clearMemory() {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	cache.memory = map[string]nativeMemoryCover{}
	cache.memorySize = 0
}

func (cache *nativeCoverCache) loadAddressMemory(ctx context.Context, drama LibraryDrama, force bool) ([]byte, error) {
	drama.Cover = cache.downloader.repairCover(drama)
	address, err := url.Parse(drama.Cover)
	if err != nil || !ValidNativeCoverURL(address) {
		return nil, errors.New("海报地址无效")
	}
	source := canonicalProviderSource(drama.Source)
	if source == "" {
		source = SourceFromDramaID(drama.ID)
	}
	referer := nativeCoverReferer(cache.downloader, source, drama.Cover)
	digest := sha256.Sum256([]byte(source + "\x00" + drama.Cover + "\x00" + referer))
	key := hex.EncodeToString(digest[:])
	cache.mu.Lock()
	if !force {
		if entry, found := cache.memory[key]; found {
			entry.usedAt = time.Now()
			cache.memory[key] = entry
			cache.mu.Unlock()
			return entry.data, nil
		}
	}
	call := cache.memoryPending[key]
	if call == nil {
		if len(cache.memoryPending) >= 256 {
			cache.mu.Unlock()
			return nil, errors.New("海报正在加载，请稍后重试")
		}
		call = &nativeMemoryCoverCall{done: make(chan struct{})}
		cache.memoryPending[key] = call
		go cache.fetchMemory(key, drama, referer, call)
	}
	cache.mu.Unlock()
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-call.done:
		return call.data, call.err
	}
}

func (cache *nativeCoverCache) fetchMemory(key string, drama LibraryDrama, referer string, call *nativeMemoryCoverCall) {
	ctx, cancel := context.WithTimeout(withProxySource(context.Background(), drama.Source), 25*time.Second)
	defer cancel()
	var data []byte
	var err error
	select {
	case cache.slots <- struct{}{}:
		data, err = cache.download(ctx, drama.Cover, referer)
		<-cache.slots
	case <-ctx.Done():
		err = ctx.Err()
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if err == nil && int64(len(data)) <= nativeCoverMemoryBytes {
		cache.memorySize -= int64(len(cache.memory[key].data))
		cache.memory[key] = nativeMemoryCover{data: data, usedAt: time.Now()}
		cache.memorySize += int64(len(data))
		cache.pruneMemory(key)
	}
	call.data, call.err = data, err
	delete(cache.memoryPending, key)
	close(call.done)
}

func (cache *nativeCoverCache) pruneMemory(keep string) {
	if cache.memorySize <= nativeCoverMemoryBytes && len(cache.memory) <= nativeCoverMemoryEntries {
		return
	}
	keys := make([]string, 0, len(cache.memory))
	for key := range cache.memory {
		if key != keep {
			keys = append(keys, key)
		}
	}
	sort.Slice(keys, func(i, j int) bool { return cache.memory[keys[i]].usedAt.Before(cache.memory[keys[j]].usedAt) })
	for _, key := range keys {
		if cache.memorySize <= nativeCoverMemoryBytes && len(cache.memory) <= nativeCoverMemoryEntries {
			break
		}
		cache.memorySize -= int64(len(cache.memory[key].data))
		delete(cache.memory, key)
	}
}
