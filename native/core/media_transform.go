package core

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/binary"
	"errors"
	"hash/crc32"
	"io"
	"net/http"
	"path"
	"regexp"
	"strings"
)

const (
	pngMagic         = "\x89PNG\r\n\x1a\n"
	hlsSegmentLimit  = 16 << 20
	hlsPlaylistLimit = 4 << 20
)

var (
	pngChunkRule      = regexp.MustCompile(`^pngChunk:[A-Za-z][a-z][A-Z][A-Za-z]$`)
	errMediaTransform = errors.New("不支持的 HLS 媒体处理规则")
	errWrappedMedia   = errors.New("HLS 包装数据无效或超过大小限制")
)

type MediaTransform struct {
	Playlist string `json:"playlist"`
	Segment  string `json:"segment"`
}

func (rules MediaTransform) validate() error {
	if rules.Playlist != "" && !pngChunkRule.MatchString(rules.Playlist) {
		return errMediaTransform
	}
	if rules.Segment != "" && rules.Segment != "pngPrefix" && !pngChunkRule.MatchString(rules.Segment) {
		return errMediaTransform
	}
	return nil
}

func (media ProviderMedia) validateTransforms() error {
	if err := media.MediaTransform.validate(); err != nil {
		return err
	}
	if media.MediaTransform != (MediaTransform{}) && len(media.CENCKey) > 0 {
		return errMediaTransform
	}
	for _, variant := range media.Variants {
		if err := variant.validateTransforms(); err != nil {
			return err
		}
	}
	return nil
}

type hlsTransformState struct {
	ranged, mapped, encrypted bool
}

func (state *hlsTransformState) observe(line string) {
	switch {
	case strings.HasPrefix(line, "#EXT-X-BYTERANGE:"):
		state.ranged = true
	case strings.HasPrefix(line, "#EXT-X-MAP:"):
		state.mapped = true
	case strings.HasPrefix(line, "#EXT-X-KEY:"):
		state.encrypted = nativeHLSAttributes(line)["METHOD"] != "NONE"
	}
}

func (state *hlsTransformState) segmentRule(rule, reference string) string {
	ranged := state.ranged
	state.ranged = false
	if rule == "" || ranged || state.mapped || state.encrypted {
		return ""
	}
	name, _, _ := strings.Cut(reference, "?")
	name, _, _ = strings.Cut(name, "#")
	switch strings.ToLower(path.Ext(name)) {
	case ".m4s", ".mp4", ".aac", ".m4a", ".mp3", ".vtt", ".webvtt", ".key":
		return ""
	}
	return rule
}

func scanPNG(ctx context.Context, data []byte, chunkName string) ([]byte, int, error) {
	if !bytes.HasPrefix(data, []byte(pngMagic)) {
		return nil, 0, errWrappedMedia
	}
	rest := data[len(pngMagic):]
	var payload []byte
	for i := 0; len(rest) >= 12 && i < 4096; i++ {
		if err := ctx.Err(); err != nil {
			return nil, 0, err
		}
		size := int64(binary.BigEndian.Uint32(rest))
		if size > int64(len(rest)-12) {
			return nil, 0, errWrappedMedia
		}
		end := 8 + int(size)
		kind := string(rest[4:8])
		if i == 0 && (kind != "IHDR" || size != 13) {
			return nil, 0, errWrappedMedia
		}
		if crc32.ChecksumIEEE(rest[4:end]) != binary.BigEndian.Uint32(rest[end:end+4]) {
			return nil, 0, errWrappedMedia
		}
		if kind == chunkName {
			if payload != nil || size < 2 {
				return nil, 0, errWrappedMedia
			}
			payload = rest[8:end]
		}
		rest = rest[end+4:]
		if kind != "IEND" {
			continue
		}
		if size != 0 {
			return nil, 0, errWrappedMedia
		}
		return payload, len(data) - len(rest), nil
	}
	return nil, 0, errWrappedMedia
}

func unwrapPNG(ctx context.Context, data []byte, rule string, limit int64) ([]byte, error) {
	if !bytes.HasPrefix(data, []byte(pngMagic)) {
		return data, nil
	}
	chunkName := strings.TrimPrefix(rule, "pngChunk:")
	payload, offset, err := scanPNG(ctx, data, chunkName)
	if err != nil {
		return nil, err
	}
	if rule == "pngPrefix" {
		return data[offset:], nil
	}
	if len(payload) < 2 || payload[0] > 1 {
		return nil, errWrappedMedia
	}
	if payload[0] == 0 {
		return payload[1:], nil
	}
	input := bytes.NewReader(payload[1:])
	reader, err := zlib.NewReader(input)
	if err != nil {
		return nil, errWrappedMedia
	}
	defer reader.Close()
	body, err := readMediaBody(&transformReader{ctx, reader}, -1, limit)
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	if err != nil || input.Len() != 0 {
		return nil, errWrappedMedia
	}
	return body, nil
}

type transformReader struct {
	ctx context.Context
	io.Reader
}

func (r *transformReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.Reader.Read(p)
}

func readTransformedHLS(ctx context.Context, response *http.Response, rule string, playlist bool, limit int64) ([]byte, error) {
	if response.StatusCode != http.StatusOK || response.Header.Get("Content-Range") != "" {
		return nil, errWrappedMedia
	}
	data, err := readMediaBody(response.Body, response.ContentLength, limit)
	if errors.Is(err, errBodyTooLarge) {
		return nil, errWrappedMedia
	}
	if err != nil {
		return nil, err
	}
	return decodeHLS(ctx, data, rule, playlist, limit)
}

func decodeHLS(ctx context.Context, data []byte, rule string, playlist bool, limit int64) ([]byte, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, errWrappedMedia
	}
	body, err := unwrapPNG(ctx, data, rule, limit)
	if err != nil {
		return nil, err
	}
	if playlist {
		text := bytes.TrimSpace(bytes.TrimPrefix(body, []byte("\xef\xbb\xbf")))
		if !bytes.HasPrefix(text, []byte("#EXTM3U")) {
			return nil, errWrappedMedia
		}
		return text, nil
	}
	if !validTSPackets(body) {
		return nil, errWrappedMedia
	}
	return body, nil
}

func validTSPackets(body []byte) bool {
	if len(body) < 3*188 || len(body)%188 != 0 {
		return false
	}
	for offset := 0; offset < len(body); offset += 188 {
		if body[offset] != 0x47 || body[offset+3]&0x30 == 0 {
			return false
		}
	}
	return true
}
