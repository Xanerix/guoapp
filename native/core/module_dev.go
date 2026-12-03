package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"

	"golang.org/x/net/html"
)

var moduleMediaHintPattern = regexp.MustCompile(`https?://[^\s"'<>\\)]+\.(?:m3u8|mp4|flv|mkv)[^\s"'<>\\)]*`)

func (engine *nativeEngine) siteFetch(input nativeInput) (any, error) {
	data, err := engine.siteFetchData(input)
	if err != nil {
		return nil, err
	}
	body, _ := data["body"].(string)
	delete(data, "body")
	data["bodyLength"] = len(body)
	data["body"] = body
	return data, nil
}

const (
	siteFetchDefaultLimit = 4 << 20
	siteFetchMaxLimit     = 32 << 20
)

func (engine *nativeEngine) siteFetchData(input nativeInput) (map[string]any, error) {
	data, err := engine.siteFetchLimited(input)
	if err == nil {
		return data, nil
	}
	if !strings.Contains(err.Error(), "读取失败") && !strings.Contains(err.Error(), "数据过大") {
		return nil, err
	}
	fallback, fallbackErr := engine.siteFetchDirect(input)
	if fallback != nil {
		fallback["fallback"] = true
		if fallbackErr != nil {
			fallback["error"] = fallbackErr.Error()
		}
		return fallback, nil
	}
	return nil, fmt.Errorf("%v（直连诊断：%v）", err, fallbackErr)
}

func (engine *nativeEngine) siteRequest(input nativeInput) (string, string, map[string]string, []byte, int64, time.Duration, error) {
	address := strings.TrimSpace(input.URL)
	if address == "" {
		return "", "", nil, nil, 0, 0, errors.New("需要 url")
	}
	parsed, err := url.Parse(address)
	if err != nil || parsed.Host == "" || parsed.Scheme != "http" && parsed.Scheme != "https" {
		return "", "", nil, nil, 0, 0, errors.New("url 无效")
	}
	limit := input.MaxBytes
	if limit <= 0 || limit > siteFetchMaxLimit {
		limit = siteFetchDefaultLimit
	}
	timeout := time.Duration(input.TimeoutMS) * time.Millisecond
	if timeout <= 0 || timeout > time.Minute {
		timeout = 15 * time.Second
	}
	method := strings.TrimSpace(input.Method)
	if method == "" {
		method = "GET"
	}
	headers := map[string]string{"User-Agent": UserAgent}
	for name, value := range input.Headers {
		if strings.TrimSpace(name) != "" {
			headers[name] = value
		}
	}
	var body []byte
	if input.Body != "" {
		body = []byte(input.Body)
	}
	return address, method, headers, body, limit, timeout, nil
}

func (engine *nativeEngine) siteFetchLimited(input nativeInput) (map[string]any, error) {
	address, method, headers, body, limit, timeout, err := engine.siteRequest(input)
	if err != nil {
		return nil, err
	}
	started := time.Now()
	response, err := engine.downloader.Fetch(context.Background(), HTTPRequest{
		Label: "MCP", Method: method, URL: address, Header: headers, Body: body,
		Limit: limit, Timeout: timeout, FollowRedirects: !input.NoRedirect, AnyStatus: true,
	})
	elapsed := time.Since(started)
	if err != nil {
		engine.downloader.recordMCPRequest(input, address, 0, 0, elapsed, err)
		return nil, err
	}
	engine.downloader.recordMCPRequest(input, address, response.Status, len(response.Body), elapsed, nil)
	return map[string]any{
		"status": response.Status, "url": response.URL, "headers": response.Header,
		"body": string(response.Body), "bytes": len(response.Body),
		"oversized": response.Oversized, "blocked": response.Blocked,
		"durationMs": elapsed.Milliseconds(),
	}, nil
}

func (engine *nativeEngine) siteFetchDirect(input nativeInput) (map[string]any, error) {
	address, method, headers, body, limit, timeout, err := engine.siteRequest(input)
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	var payload io.Reader
	if len(body) > 0 {
		payload = strings.NewReader(string(body))
	}
	request, err := http.NewRequestWithContext(ctx, method, address, payload)
	if err != nil {
		return nil, errors.New("url 无效")
	}
	for name, value := range headers {
		request.Header.Set(name, value)
	}
	request.Header.Set("Accept", "*/*")
	client := engine.downloader.client
	if input.Direct && engine.downloader != nil {
		client = engine.downloader.directClient()
	}
	if client == nil {
		client = http.DefaultClient
	}
	redirectClient := *client
	if input.NoRedirect {
		redirectClient.CheckRedirect = func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		}
	} else {
		redirectClient.CheckRedirect = nil
	}
	client = &redirectClient
	started := time.Now()
	response, err := client.Do(request)
	elapsed := time.Since(started)
	if err != nil {
		engine.downloader.recordMCPRequest(input, address, 0, 0, elapsed, err)
		return nil, fmt.Errorf("MCP连接失败：%w", err)
	}
	defer response.Body.Close()
	data, readErr := io.ReadAll(io.LimitReader(response.Body, limit+1))
	oversized := int64(len(data)) > limit
	engine.downloader.recordMCPRequest(input, address, response.StatusCode, len(data), elapsed, readErr)
	finalURL := address
	if response.Request != nil && response.Request.URL != nil {
		finalURL = response.Request.URL.String()
	}
	headersMap := map[string][]string{}
	for name, values := range response.Header {
		headersMap[name] = values
	}
	result := map[string]any{
		"status": response.StatusCode, "url": finalURL, "headers": headersMap,
		"body": string(data), "bytes": len(data), "oversized": oversized,
		"durationMs": elapsed.Milliseconds(),
	}
	if readErr != nil {
		return result, fmt.Errorf("MCP读取响应失败：%w", readErr)
	}
	return result, nil
}

func (d *Downloader) recordMCPRequest(input nativeInput, address string, status, bytes int, duration time.Duration, failure error) {
	if d == nil || d.diagnostics == nil {
		return
	}
	parsed, parseErr := url.Parse(address)
	host, path := address, ""
	if parseErr == nil {
		host = parsed.Hostname()
		if parsed.Path != "" {
			path = parsed.Path
		}
	}
	level, message := "info", input.Method+" "+path
	if failure != nil {
		level, message = "error", message+"："+failure.Error()
	} else {
		message = fmt.Sprintf("%s → HTTP %d", message, status)
	}
	d.recordDiagnostic(diagnosticEvent{
		Event: "mcp.request", Level: level, Host: host, HTTPStatus: status,
		Bytes: bytes, DurationMS: duration.Milliseconds(), Message: Truncate(message, 512),
	})
}

func (engine *nativeEngine) siteInspect(input nativeInput) (any, error) {
	data, err := engine.siteFetchData(input)
	if err != nil {
		return nil, err
	}
	body, _ := data["body"].(string)
	base := strings.TrimSpace(input.URL)
	if final, ok := data["url"].(string); ok && final != "" {
		base = final
	}
	summary := inspectHTML(body, base)
	summary["status"] = data["status"]
	summary["finalUrl"] = data["url"]
	summary["bytes"] = data["bytes"]
	summary["oversized"] = data["oversized"]
	return summary, nil
}

func inspectHTML(text, base string) map[string]any {
	summary := map[string]any{"title": ""}
	document, err := html.Parse(strings.NewReader(text))
	if err != nil {
		summary["error"] = "网页无法解析"
		return summary
	}
	var title string
	meta := map[string]string{}
	links := []map[string]string{}
	images := []map[string]string{}
	scripts := []string{}
	inlineScripts := []string{}
	jsonLd := []any{}
	seenLinks := map[string]bool{}
	seenImages := map[string]bool{}
	totalLinks := 0
	totalImages := 0
	walkHTML(document, func(node *html.Node) {
		if node.Type != html.ElementNode {
			return
		}
		switch node.Data {
		case "title":
			if title == "" {
				title = strings.TrimSpace(htmlText(node))
			}
		case "meta":
			name := htmlAttr(node, "name")
			if name == "" {
				name = htmlAttr(node, "property")
			}
			content := htmlAttr(node, "content")
			if name != "" && content != "" && len(meta) < 40 {
				meta[name] = content
			}
		case "a":
			totalLinks++
			href := strings.TrimSpace(htmlAttr(node, "href"))
			if href == "" || strings.HasPrefix(href, "#") || strings.HasPrefix(strings.ToLower(href), "javascript:") {
				return
			}
			href = resolveHTMLURL(base, href)
			if href == "" || seenLinks[href] || len(links) >= 200 {
				return
			}
			seenLinks[href] = true
			links = append(links, map[string]string{"href": href, "text": truncateHTMLText(htmlText(node), 80)})
		case "img":
			totalImages++
			src := strings.TrimSpace(htmlAttr(node, "src"))
			if src == "" {
				src = strings.TrimSpace(htmlAttr(node, "data-src"))
			}
			if src == "" {
				return
			}
			src = resolveHTMLURL(base, src)
			if src == "" || seenImages[src] || len(images) >= 100 {
				return
			}
			seenImages[src] = true
			images = append(images, map[string]string{"src": src, "alt": truncateHTMLText(htmlAttr(node, "alt"), 80)})
		case "script":
			if strings.EqualFold(strings.TrimSpace(htmlAttr(node, "type")), "application/ld+json") {
				raw := strings.TrimSpace(htmlText(node))
				if raw != "" && len(jsonLd) < 5 {
					var value any
					if json.Unmarshal([]byte(raw), &value) == nil {
						jsonLd = append(jsonLd, value)
					}
				}
				return
			}
			if src := strings.TrimSpace(htmlAttr(node, "src")); src != "" {
				if len(scripts) < 40 {
					scripts = append(scripts, resolveHTMLURL(base, src))
				}
				return
			}
			code := strings.ToLower(htmlText(node))
			if len(inlineScripts) < 10 && (strings.Contains(code, "m3u8") || strings.Contains(code, "player") || strings.Contains(code, "video")) {
				inlineScripts = append(inlineScripts, truncateHTMLText(htmlText(node), 400))
			}
		}
	})
	summary["title"] = title
	summary["meta"] = meta
	summary["links"] = links
	summary["images"] = images
	summary["scripts"] = scripts
	summary["inlineScripts"] = inlineScripts
	summary["jsonLd"] = jsonLd
	summary["media"] = mediaHints(text, 30)
	summary["totalLinks"] = totalLinks
	summary["totalImages"] = totalImages
	return summary
}

func walkHTML(node *html.Node, visit func(*html.Node)) {
	visit(node)
	for child := node.FirstChild; child != nil; child = child.NextSibling {
		walkHTML(child, visit)
	}
}

func htmlAttr(node *html.Node, name string) string {
	for _, attribute := range node.Attr {
		if strings.EqualFold(attribute.Key, name) {
			return attribute.Val
		}
	}
	return ""
}

func htmlText(node *html.Node) string {
	var builder strings.Builder
	var collect func(*html.Node)
	collect = func(current *html.Node) {
		if current.Type == html.TextNode {
			builder.WriteString(current.Data)
		}
		for child := current.FirstChild; child != nil; child = child.NextSibling {
			collect(child)
		}
	}
	collect(node)
	return strings.Join(strings.Fields(builder.String()), " ")
}

func truncateHTMLText(text string, limit int) string {
	text = strings.Join(strings.Fields(text), " ")
	if len(text) <= limit {
		return text
	}
	return text[:limit] + "…"
}

func resolveHTMLURL(base, ref string) string {
	ref = strings.TrimSpace(ref)
	if ref == "" {
		return ""
	}
	baseURL, err := url.Parse(base)
	if err != nil {
		return ref
	}
	refURL, err := url.Parse(ref)
	if err != nil {
		return ref
	}
	return baseURL.ResolveReference(refURL).String()
}

func mediaHints(text string, limit int) []string {
	matches := moduleMediaHintPattern.FindAllString(text, -1)
	out := []string{}
	seen := map[string]bool{}
	for _, match := range matches {
		match = strings.TrimRight(match, ".,;")
		if seen[match] {
			continue
		}
		seen[match] = true
		out = append(out, match)
		if len(out) >= limit {
			break
		}
	}
	return out
}
