package core

import (
	"bufio"
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptrace"
	"strconv"
	"sync/atomic"
	"time"
)

var streamTransformSlots = make(chan struct{}, 2)

func (stream *nativeStreamServer) serveTransformedHLS(ctx context.Context, writer http.ResponseWriter, request *http.Request, token string, session *nativeStreamSession, asset nativeStreamAsset, info nativeStreamDiagnostic) {
	playlist := asset.kind != "segment"
	if playlist && request.Method == http.MethodHead {
		writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		return
	}
	select {
	case streamTransformSlots <- struct{}{}:
		defer func() { <-streamTransformSlots }()
	case <-ctx.Done():
		return
	}
	ctx, cancel := context.WithTimeout(ctx, 45*time.Second)
	defer cancel()
	upstream, err := http.NewRequestWithContext(ctx, http.MethodGet, asset.address, nil)
	if err != nil {
		http.Error(writer, "媒体地址无效", http.StatusBadGateway)
		return
	}
	upstream.Header.Set("Referer", session.referer)
	upstream.Header.Set("Accept-Encoding", "identity")
	started := time.Now()
	var reused atomic.Bool
	var firstByte atomic.Int64
	traceSegment := !playlist && stream.downloader.diagnostics != nil && !stream.downloader.isIncognito(info.source)
	if traceSegment {
		trace := &httptrace.ClientTrace{
			GotConn:              func(c httptrace.GotConnInfo) { reused.Store(c.Reused) },
			GotFirstResponseByte: func() { firstByte.Store(time.Since(started).Milliseconds()) },
		}
		upstream = upstream.WithContext(httptrace.WithClientTrace(ctx, trace))
	}
	response, err := stream.videoRequest(session, asset, upstream)
	if err != nil {
		http.Error(writer, "读取媒体失败，请重试", http.StatusBadGateway)
		return
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK && response.StatusCode != http.StatusPartialContent {
		http.Error(writer, "读取媒体失败，请重试", response.StatusCode)
		return
	}
	var sent int64
	if traceSegment {
		defer func() {
			if sent > 0 && (session.segmentSamples.Add(1) <= 3 || time.Since(started) >= 2*time.Second) {
				stream.downloader.recordDiagnostic(diagnosticEvent{
					Event: "stream.segment", Level: "info", Source: info.source, HTTPStatus: response.StatusCode, Protocol: response.Proto,
					Message: fmt.Sprintf("trace=%s reused=%t ttfb_ms=%d elapsed_ms=%d bytes=%d", info.session, reused.Load(), firstByte.Load(), time.Since(started).Milliseconds(), sent),
				})
			}
		}()
	}
	requestedRange := request.Header.Get("Range")
	fullRead := (requestedRange == "" || requestedRange == "bytes=0-") && request.Header.Get("If-Range") == ""
	if fullRead && asset.transform == "pngPrefix" && response.StatusCode == http.StatusOK &&
		response.Header.Get("Content-Range") == "" && response.ContentLength > 4096 && response.ContentLength <= hlsSegmentLimit {
		reader := bufio.NewReader(response.Body)
		sample, _ := reader.Peek(4096)
		if bytes.HasPrefix(sample, []byte(pngMagic)) {
			_, offset, scanErr := scanPNG(ctx, sample, "")
			total := response.ContentLength - int64(offset)
			if scanErr == nil && total%188 == 0 && len(sample)-offset >= 3*188 && validTSPackets(sample[offset:offset+3*188]) {
				_, _ = reader.Discard(offset)
				sent = serveTSRange(writer, request, reader, total)
				return
			}
		}
		response.Body = io.NopCloser(reader)
	}
	limit := int64(hlsSegmentLimit)
	if playlist {
		limit = hlsPlaylistLimit
	}
	body, err := readTransformedHLS(ctx, response, asset.transform, playlist, limit)
	if err != nil {
		stream.nativeLogError(info, "transform_failed", "", err, response.Header.Get("Content-Type"))
		http.Error(writer, errWrappedMedia.Error(), http.StatusBadGateway)
		return
	}
	if playlist {
		base := asset.address
		if response.Request != nil && response.Request.URL != nil {
			base = response.Request.URL.String()
		}
		rewritten, err := stream.nativeRewrite(token, session, string(body), base)
		if err != nil {
			http.Error(writer, "播放列表无效", http.StatusBadGateway)
			return
		}
		writer.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		_, _ = writer.Write([]byte(session.lanPlaylist(request, rewritten)))
		return
	}
	writer.Header().Set("Content-Type", "video/mp2t")
	sent = int64(len(body))
	http.ServeContent(writer, request, "segment.ts", time.Time{}, bytes.NewReader(body))
}

func serveTSRange(writer http.ResponseWriter, request *http.Request, reader io.Reader, total int64) int64 {
	header := writer.Header()
	header.Set("Content-Type", "video/mp2t")
	header.Set("Accept-Ranges", "bytes")
	header.Set("Content-Length", strconv.FormatInt(total, 10))
	if request.Header.Get("Range") == "bytes=0-" {
		header.Set("Content-Range", fmt.Sprintf("bytes 0-%d/%d", total-1, total))
		writer.WriteHeader(http.StatusPartialContent)
	}
	if request.Method == http.MethodHead {
		return 0
	}
	buf := getStreamCopyBuffer()
	defer putStreamCopyBuffer(buf)
	n, _ := io.CopyBuffer(streamWriterOnly{writer}, io.LimitReader(reader, total), buf[:])
	return n
}
