package core

import (
	"math"
	"net/url"
	"path"
	"strconv"
	"strings"
	"time"
)

func parseExtInfSeconds(line string) (float64, bool) {
	if !strings.HasPrefix(line, "#EXTINF:") {
		return 0, false
	}
	value := strings.TrimSpace(strings.TrimPrefix(line, "#EXTINF:"))
	if comma := strings.IndexByte(value, ','); comma >= 0 {
		value = value[:comma]
	}
	seconds, err := strconv.ParseFloat(strings.TrimSpace(value), 64)
	if err != nil || seconds < 0 || math.IsNaN(seconds) || math.IsInf(seconds, 0) {
		return 0, false
	}
	return seconds, true
}

func M3u8Duration(raw string) time.Duration {
	var total time.Duration
	for _, line := range strings.Split(raw, "\n") {
		seconds, ok := parseExtInfSeconds(strings.TrimSpace(line))
		if !ok {
			continue
		}
		total += time.Duration(seconds * float64(time.Second))
	}
	return total
}

type hlsSegment struct {
	lines        []string
	duration     float64
	scope        string
	effectiveKey string
	effectiveMap string
	hasKey       bool
	hasMap       bool
}

type hlsBlock struct {
	segments []hlsSegment
	duration float64
}

func (block hlsBlock) allOutsideScope(scope string) bool {
	if scope == "" || len(block.segments) == 0 {
		return false
	}
	for _, segment := range block.segments {
		if segment.scope == "" || segment.scope == scope {
			return false
		}
	}
	return true
}

func hlsSegmentScope(base *url.URL, reference string) string {
	relative, err := url.Parse(reference)
	if err != nil {
		return ""
	}
	resolved := relative
	if base != nil {
		resolved = base.ResolveReference(relative)
	}
	host := strings.ToLower(resolved.Hostname())
	dir := strings.ToLower(path.Dir(resolved.Path))
	if host == "" && dir == "." {
		return ""
	}
	return host + dir
}

func normalizeHLSKeyLine(line string) string {
	trimmed := strings.TrimSpace(line)
	if nativeHLSAttributes(trimmed)["METHOD"] == "NONE" {
		return ""
	}
	return line
}

func FilterHLSAds(body, base string) string {
	if !strings.Contains(body, "#EXT-X-DISCONTINUITY") ||
		!strings.Contains(body, "#EXT-X-ENDLIST") ||
		strings.Contains(body, "#EXT-X-STREAM-INF:") ||
		strings.Contains(body, "#EXT-X-I-FRAME-STREAM-INF:") {
		return body
	}
	baseURL, _ := url.Parse(base)
	lines := strings.Split(strings.ReplaceAll(body, "\r\n", "\n"), "\n")

	var header []string
	var footer []string
	var blocks []hlsBlock
	var current hlsBlock
	var pending []string
	inSegments := false
	pendingDuration := 0.0
	pendingHasKey := false
	pendingHasMap := false
	activeKey := ""
	activeMap := ""

	flushBlock := func() {
		if len(current.segments) > 0 {
			blocks = append(blocks, current)
			current = hlsBlock{}
		}
	}

	for index, line := range lines {
		text := strings.TrimSpace(line)
		if text == "#EXT-X-ENDLIST" {
			flushBlock()
			footer = append(footer, lines[index:]...)
			break
		}
		if text == "#EXT-X-DISCONTINUITY" {
			if inSegments {
				flushBlock()
			}
			continue
		}
		if text == "" {
			if !inSegments {
				header = append(header, line)
			}
			continue
		}
		if strings.HasPrefix(text, "#") {
			if strings.HasPrefix(text, "#EXT-X-KEY:") {
				activeKey = normalizeHLSKeyLine(line)
				pendingHasKey = true
				inSegments = true
				pending = append(pending, line)
				continue
			}
			if strings.HasPrefix(text, "#EXT-X-MAP:") {
				activeMap = line
				pendingHasMap = true
				inSegments = true
				pending = append(pending, line)
				continue
			}
			if seconds, ok := parseExtInfSeconds(text); ok {
				pendingDuration = seconds
				inSegments = true
				pending = append(pending, line)
				continue
			}
			if strings.HasPrefix(text, "#EXT-X-BYTERANGE:") ||
				strings.HasPrefix(text, "#EXT-X-PROGRAM-DATE-TIME:") ||
				strings.HasPrefix(text, "#EXT-X-GAP") ||
				strings.HasPrefix(text, "#EXT-X-BITRATE:") {
				inSegments = true
				pending = append(pending, line)
				continue
			}
			if !inSegments {
				header = append(header, line)
			} else {
				pending = append(pending, line)
			}
			continue
		}

		inSegments = true
		segment := hlsSegment{
			lines:        append(pending, line),
			duration:     pendingDuration,
			scope:        hlsSegmentScope(baseURL, text),
			effectiveKey: activeKey,
			effectiveMap: activeMap,
			hasKey:       pendingHasKey,
			hasMap:       pendingHasMap,
		}
		current.segments = append(current.segments, segment)
		current.duration += pendingDuration
		pending = nil
		pendingDuration = 0
		pendingHasKey = false
		pendingHasMap = false
	}
	flushBlock()
	if len(blocks) < 2 {
		return body
	}

	totalDuration := 0.0
	maxBlockDuration := 0.0
	scopeDurations := map[string]float64{}
	for _, block := range blocks {
		totalDuration += block.duration
		if block.duration > maxBlockDuration {
			maxBlockDuration = block.duration
		}
		for _, segment := range block.segments {
			if segment.scope != "" {
				scopeDurations[segment.scope] += segment.duration
			}
		}
	}
	if totalDuration <= 0 || maxBlockDuration <= 0 {
		return body
	}

	mainScope := ""
	mainScopeDuration := 0.0
	for scope, duration := range scopeDurations {
		if duration > mainScopeDuration {
			mainScope = scope
			mainScopeDuration = duration
		}
	}

	isMain := make([]bool, len(blocks))
	mainDuration := 0.0
	firstMain, lastMain := -1, -1
	for i, block := range blocks {
		if block.duration >= 30 || block.duration >= maxBlockDuration*0.4 {
			isMain[i] = true
			mainDuration += block.duration
			if firstMain < 0 {
				firstMain = i
			}
			lastMain = i
		}
	}
	if mainDuration < totalDuration*0.7 {
		return body
	}

	hasDominantScope := mainScope != "" && mainScopeDuration >= totalDuration*0.75
	ad := make([]bool, len(blocks))
	removed := false
	keptDuration := 0.0
	for i, block := range blocks {
		if !isMain[i] {
			foreignShort := hasDominantScope &&
				block.allOutsideScope(mainScope) &&
				block.duration > 0 &&
				block.duration <= 90 &&
				block.duration < totalDuration*0.2
			midrollShort := firstMain >= 0 &&
				i > firstMain &&
				i < lastMain &&
				block.duration > 0 &&
				block.duration <= 30
			if foreignShort || midrollShort {
				ad[i] = true
				removed = true
				continue
			}
		}
		keptDuration += block.duration
	}
	if !removed || keptDuration < totalDuration*0.5 {
		return body
	}

	output := make([]string, 0, len(lines))
	output = append(output, header...)
	prevKept := -1
	emittedKey := ""
	emittedMap := ""
	for i, block := range blocks {
		if ad[i] {
			continue
		}
		if prevKept >= 0 && i == prevKept+1 {
			output = append(output, "#EXT-X-DISCONTINUITY")
		}
		for _, segment := range block.segments {
			if !segment.hasKey && segment.effectiveKey != emittedKey {
				if segment.effectiveKey != "" {
					output = append(output, segment.effectiveKey)
				} else {
					output = append(output, "#EXT-X-KEY:METHOD=NONE")
				}
				emittedKey = segment.effectiveKey
			}
			if !segment.hasMap && segment.effectiveMap != emittedMap && segment.effectiveMap != "" {
				output = append(output, segment.effectiveMap)
				emittedMap = segment.effectiveMap
			}
			for _, line := range segment.lines {
				trimmed := strings.TrimSpace(line)
				if strings.HasPrefix(trimmed, "#EXT-X-KEY:") {
					emittedKey = normalizeHLSKeyLine(line)
				} else if strings.HasPrefix(trimmed, "#EXT-X-MAP:") {
					emittedMap = line
				}
				output = append(output, line)
			}
		}
		prevKept = i
	}
	output = append(output, footer...)
	return strings.Join(output, "\n")
}
