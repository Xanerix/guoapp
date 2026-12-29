package core

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
)

func (stream *nativeStreamServer) nativeOpenLocalCENC(filePath string, key []byte) (string, string) {
	tokenBytes := make([]byte, 24)
	if _, err := rand.Read(tokenBytes); err != nil {
		panic(err)
	}
	token := hex.EncodeToString(tokenBytes)
	ctx, cancel := context.WithCancel(context.Background())
	stream.listenerMu.Lock()
	origin := stream.address
	stream.listenerMu.Unlock()
	session := &nativeStreamSession{
		origin:       origin,
		assets:       map[string]nativeStreamAsset{},
		cencKey:      append([]byte(nil), key...),
		cencAuto:     true,
		ctx:          ctx,
		cancel:       cancel,
		lastUsed:     time.Now(),
		diagnosticID: nativeStreamID(token),
	}
	stream.mu.Lock()
	for id, old := range stream.sessions {
		if time.Since(old.lastUsed) > 10*time.Minute {
			stream.nativeCancel(old, "idle_expired")
			delete(stream.sessions, id)
		}
	}
	if len(stream.sessions) >= 8 {
		oldest := ""
		for id, old := range stream.sessions {
			if oldest == "" || old.lastUsed.Before(stream.sessions[oldest].lastUsed) {
				oldest = id
			}
		}
		stream.nativeCancel(stream.sessions[oldest], "capacity_eviction")
		delete(stream.sessions, oldest)
	}
	stream.sessions[token] = session
	stream.mu.Unlock()
	entry := nativeStreamAsset{kind: "media", address: filePath, localFile: filePath, contentType: "video/mp4"}
	return stream.nativeAsset(token, session, entry), token
}

func (stream *nativeStreamServer) cencRange(ctx context.Context, session *nativeStreamSession, address string, start, end int64) (*http.Response, int64, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		return nil, 0, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Referer", session.referer)
	request.Header.Set("Range", "bytes="+strconv.FormatInt(start, 10)+"-"+strconv.FormatInt(end, 10))
	response, err := stream.videoRequest(session, nativeStreamAsset{kind: "media", address: address}, request)
	if err != nil {
		return nil, 0, err
	}
	a, b, total, valid := nativeContentRange(response.Header.Get("Content-Range"))
	if response.StatusCode != http.StatusPartialContent || !valid || a != start || b != min(end, total-1) || (response.ContentLength >= 0 && response.ContentLength != b-a+1) {
		_ = response.Body.Close()
		return nil, 0, fmt.Errorf("视频服务器不支持按位置读取（HTTP %d）", response.StatusCode)
	}
	return response, total, nil
}

func (stream *nativeStreamServer) cencBytes(ctx context.Context, session *nativeStreamSession, asset nativeStreamAsset, start, end int64) ([]byte, int64, error) {
	if asset.localFile != "" {
		file, err := os.Open(asset.localFile)
		if err != nil {
			return nil, 0, err
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil {
			return nil, 0, err
		}
		total := info.Size()
		if start >= total {
			return nil, total, nil
		}
		limit := min(end, total-1) - start + 1
		data := make([]byte, limit)
		read, err := file.ReadAt(data, start)
		if err != nil && !errors.Is(err, io.EOF) {
			return nil, 0, err
		}
		return data[:read], total, nil
	}
	if len(asset.data) > 0 && asset.total > 0 && start >= 0 && start < int64(len(asset.data)) {
		cachedEnd := min(end, int64(len(asset.data))-1)
		if cachedEnd >= end || cachedEnd == asset.total-1 {
			return append([]byte{}, asset.data[start:cachedEnd+1]...), asset.total, nil
		}
	}
	response, total, err := stream.cencRange(ctx, session, asset.address, start, end)
	if err != nil {
		return nil, 0, err
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, end-start+1))
	return data, total, err
}

func (stream *nativeStreamServer) cencLayout(ctx context.Context, session *nativeStreamSession, asset nativeStreamAsset) (*cencLayout, error) {
	session.cencMu.Lock()
	defer session.cencMu.Unlock()
	if session.cenc != nil {
		return session.cenc, nil
	}
	const window = 1 << 20
	position, origin := int64(0), int64(0)
	data, total, err := stream.cencBytes(ctx, session, asset, 0, window-1)
	if err != nil {
		return nil, err
	}
	var prefix []byte
	if asset.localFile == "" && len(asset.data) == 0 && len(data) > 0 && total > 0 {
		prefix = data
	}
	for range 64 {
		if position+16 > origin+int64(len(data)) {
			if position+16 > total {
				break
			}
			origin = position
			if data, _, err = stream.cencBytes(ctx, session, asset, origin, origin+window-1); err != nil {
				return nil, err
			}
		}
		if position+16 > origin+int64(len(data)) {
			break
		}
		head := data[position-origin:]
		size := int64(binary.BigEndian.Uint32(head))
		if size == 1 {
			size = int64(binary.BigEndian.Uint64(head[8:]))
		} else if size == 0 {
			size = total - position
		}
		if size < 8 || size > total-position {
			break
		}
		if string(head[4:8]) != "moov" {
			position += size
			continue
		}
		if size > 64<<20 {
			break
		}
		if position+size > origin+int64(len(data)) {
			origin = position
			if data, _, err = stream.cencBytes(ctx, session, asset, position, position+size-1); err != nil {
				return nil, err
			}
		}
		if position+size > origin+int64(len(data)) {
			break
		}
		moov := append([]byte{}, data[position-origin:position-origin+size]...)
		layout, err := newCENCLayout(moov, position, total, session.cencKey)
		if err != nil {
			return nil, err
		}
		if len(prefix) > 0 {
			session.cencPrefix = prefix
			session.cencPrefixTotal = total
		}
		session.cenc = layout
		return layout, nil
	}
	return nil, errCENCLayout
}

func (stream *nativeStreamServer) warmCENC(token string) {
	stream.mu.Lock()
	session := stream.sessions[token]
	stream.mu.Unlock()
	if session == nil || len(session.cencKey) == 0 {
		return
	}
	var asset nativeStreamAsset
	var found bool
	session.mu.Lock()
	for _, candidate := range session.assets {
		if candidate.kind == "media" && candidate.localFile == "" {
			asset = candidate
			found = true
			break
		}
	}
	session.mu.Unlock()
	if !found {
		return
	}
	ctx, cancel := context.WithTimeout(
		providerMediaContext(withProxySource(session.ctx, session.source), session.credentials),
		8*time.Second,
	)
	defer cancel()
	_, _ = stream.cencLayout(ctx, session, asset)
}

func (stream *nativeStreamServer) nativeDecrypt(ctx context.Context, token string, media ProviderMedia) error {
	stream.mu.Lock()
	session := stream.sessions[token]
	stream.mu.Unlock()
	if session == nil {
		return errors.New("播放已结束")
	}
	session.cencKey = media.CENCKey
	session.cencAuto = true
	_, err := stream.cencLayout(providerMediaContext(withProxySource(ctx, session.source), session.credentials), session, nativeStreamAsset{address: media.URL})
	return err
}

func cencRequestRange(header string, total int64) (int64, int64, bool) {
	if header == "" {
		return 0, total - 1, true
	}
	value, found := strings.CutPrefix(header, "bytes=")
	first, last, dashed := strings.Cut(value, "-")
	if !found || !dashed || strings.Contains(value, ",") {
		return 0, 0, false
	}
	if first == "" {
		suffix, err := strconv.ParseInt(last, 10, 64)
		if err != nil || suffix <= 0 {
			return 0, 0, false
		}
		return max(0, total-suffix), total - 1, true
	}
	start, err := strconv.ParseInt(first, 10, 64)
	if err != nil || start < 0 || start >= total {
		return 0, 0, false
	}
	end := total - 1
	if last != "" {
		if end, err = strconv.ParseInt(last, 10, 64); err != nil || end < start {
			return 0, 0, false
		}
		end = min(end, total-1)
	}
	return start, end, true
}

func (stream *nativeStreamServer) nativeServeDecrypted(ctx context.Context, writer http.ResponseWriter, request *http.Request, session *nativeStreamSession, asset nativeStreamAsset) {
	layout, err := stream.cencLayout(ctx, session, asset)
	if err != nil {
		http.Error(writer, err.Error(), http.StatusBadGateway)
		return
	}
	start, end, valid := cencRequestRange(request.Header.Get("Range"), layout.total)
	writer.Header().Set("Accept-Ranges", "bytes")
	if !valid {
		writer.Header().Set("Content-Range", "bytes */"+strconv.FormatInt(layout.total, 10))
		writer.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
		return
	}
	status := http.StatusOK
	if request.Header.Get("Range") != "" {
		status = http.StatusPartialContent
	}
	respond := func() {
		writer.Header().Set("Content-Type", "video/mp4")
		writer.Header().Set("Content-Length", strconv.FormatInt(end-start+1, 10))
		if status == http.StatusPartialContent {
			writer.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, layout.total))
		}
		writer.WriteHeader(status)
	}
	if request.Method == http.MethodHead {
		respond()
		return
	}
	if len(layout.moov) > 0 && start >= layout.start && end < layout.start+int64(len(layout.moov)) {
		respond()
		_, _ = writer.Write(layout.moov[start-layout.start : end-layout.start+1])
		return
	}
	if asset.localFile != "" {
		file, err := os.Open(asset.localFile)
		if err != nil {
			http.Error(writer, "读取本地媒体失败，请重试", http.StatusBadGateway)
			return
		}
		defer file.Close()
		if _, err := file.Seek(start, io.SeekStart); err != nil {
			http.Error(writer, "读取本地媒体失败，请重试", http.StatusBadGateway)
			return
		}
		respond()
		cencWriteDecrypted(writer, file, layout, start, end)
		return
	}
	var cached []byte
	upstreamStart := start
	prefixData := asset.data
	prefixTotal := asset.total
	if len(prefixData) == 0 && len(session.cencPrefix) > 0 && session.cencPrefixTotal == layout.total {
		prefixData = session.cencPrefix
		prefixTotal = session.cencPrefixTotal
	}
	if len(prefixData) > 0 && prefixTotal == layout.total && start < int64(len(prefixData)) {
		cachedEnd := min(end+1, int64(len(prefixData)))
		cached = prefixData[start:cachedEnd]
		upstreamStart = cachedEnd
	}
	var response *http.Response
	if upstreamStart <= end {
		response, _, err = stream.cencRange(ctx, session, asset.address, upstreamStart, end)
		if err != nil {
			http.Error(writer, "读取媒体失败，请重试", http.StatusBadGateway)
			return
		}
		defer response.Body.Close()
	}
	respond()
	if len(cached) > 0 && !cencWriteCached(writer, cached, layout, start) {
		return
	}
	if response != nil {
		cencWriteDecrypted(writer, response.Body, layout, upstreamStart, end)
	}
}

func cencWriteCached(writer http.ResponseWriter, cached []byte, layout *cencLayout, start int64) bool {
	buf := getStreamCopyBuffer()
	defer putStreamCopyBuffer(buf)
	chunk := buf[:]
	cursor := -1
	for offset := int64(0); offset < int64(len(cached)); {
		size := copy(chunk, cached[offset:])
		layout.applyAt(start+offset, chunk[:size], &cursor)
		if _, writeErr := writer.Write(chunk[:size]); writeErr != nil {
			return false
		}
		offset += int64(size)
	}
	return true
}

func cencWriteDecrypted(writer http.ResponseWriter, reader io.Reader, layout *cencLayout, start, end int64) {
	buf := getStreamCopyBuffer()
	defer putStreamCopyBuffer(buf)
	buffer := buf[:]
	cursor := -1
	for offset := start; offset <= end; {
		limit := min(int64(len(buffer)), end-offset+1)
		size, err := reader.Read(buffer[:limit])
		if size > 0 {
			layout.applyAt(offset, buffer[:size], &cursor)
			if _, writeErr := writer.Write(buffer[:size]); writeErr != nil {
				return
			}
			offset += int64(size)
		}
		if err != nil {
			return
		}
	}
}
