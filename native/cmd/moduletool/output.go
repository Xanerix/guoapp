package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync/atomic"
	"time"
	"unicode/utf8"

	"duanjuapp/native/core"
)

func printJSON(raw []byte) {
	fmt.Println(readable(raw))
}

func printLog(path string, offset int64) {
	file, err := os.Open(path)
	if err != nil {
		return
	}
	defer file.Close()
	if _, err := file.Seek(offset, io.SeekStart); err != nil {
		return
	}
	scanner := bufio.NewScanner(file)
	scanner.Buffer(make([]byte, 0, 64*1024), 1<<20)
	header := false
	for scanner.Scan() {
		var event struct {
			Time    time.Time `json:"time"`
			Level   string    `json:"level"`
			Event   string    `json:"event"`
			Source  string    `json:"source"`
			Message string    `json:"message"`
		}
		if json.Unmarshal(scanner.Bytes(), &event) != nil {
			continue
		}
		if !header {
			fmt.Fprintln(os.Stderr, "\n日志：")
			header = true
		}
		label := event.Event
		if event.Source != "" {
			label += " " + event.Source
		}
		fmt.Fprintf(os.Stderr, "%s %-5s %s：%s\n", event.Time.Format("15:04:05"), event.Level, label, event.Message)
	}
}

var unsafeName = regexp.MustCompile(`[^A-Za-z0-9.-]+`)

func traceWriter(dir string) func(core.ModuleExchange) {
	var count atomic.Int64
	return func(exchange core.ModuleExchange) {
		number := count.Add(1)
		method := exchange.Method
		if method == "" {
			method = "GET"
		}
		name := exchange.URL
		if parsed, err := url.Parse(exchange.URL); err == nil {
			name = parsed.Host + parsed.Path
		}
		name = strings.Trim(unsafeName.ReplaceAllString(name, "_"), "_")
		if len(name) > 60 {
			name = name[:60]
		}
		file := filepath.Join(dir, fmt.Sprintf("%03d-%s.txt", number, name))
		var out strings.Builder
		fmt.Fprintf(&out, "%s %s\n", method, exchange.URL)
		writeHeaders(&out, exchange.Header)
		if len(exchange.Body) > 0 {
			out.WriteString("\n" + readable(exchange.Body) + "\n")
		}
		elapsed := exchange.Elapsed.Round(time.Millisecond)
		status := "完成"
		if exchange.Status > 0 {
			status = fmt.Sprintf("HTTP %d", exchange.Status)
		}
		fmt.Fprintf(&out, "\n=== %s（%s）", status, elapsed)
		if exchange.FinalURL != "" && exchange.FinalURL != exchange.URL {
			out.WriteString(" " + exchange.FinalURL)
		}
		out.WriteString("\n")
		if exchange.Err != nil {
			fmt.Fprintf(&out, "错误：%v\n", exchange.Err)
		}
		for name, values := range exchange.ResponseHeader {
			for _, value := range values {
				fmt.Fprintf(&out, "%s: %s\n", name, value)
			}
		}
		if len(exchange.ResponseBody) > 0 {
			out.WriteString("\n" + readable(exchange.ResponseBody) + "\n")
		}
		_ = os.WriteFile(file, []byte(out.String()), 0o644)
		result := status
		if exchange.Err != nil {
			result += " 错误"
		}
		fmt.Fprintf(os.Stderr, "请求 %03d %s %s → %s %s\n", number, method, name, result, elapsed)
	}
}

func writeHeaders(out *strings.Builder, headers map[string]string) {
	names := make([]string, 0, len(headers))
	for name := range headers {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		fmt.Fprintf(out, "%s: %s\n", name, headers[name])
	}
}

func readable(body []byte) string {
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) > 0 && (trimmed[0] == '{' || trimmed[0] == '[') {
		if value, ok := decodeJSON(trimmed); ok {
			var out bytes.Buffer
			encoder := json.NewEncoder(&out)
			encoder.SetEscapeHTML(false)
			encoder.SetIndent("", "  ")
			if encoder.Encode(expandJSON(value)) == nil {
				return strings.TrimRight(out.String(), "\n")
			}
		}
	}
	if utf8.Valid(body) {
		return string(body)
	}
	return fmt.Sprintf("[二进制 %d 字节] % X", len(body), body[:min(len(body), 64)])
}

func decodeJSON(raw []byte) (any, bool) {
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	var value any
	if decoder.Decode(&value) != nil || decoder.More() {
		return nil, false
	}
	return value, true
}

func expandJSON(value any) any {
	switch typed := value.(type) {
	case map[string]any:
		for key, item := range typed {
			typed[key] = expandJSON(item)
		}
	case []any:
		for index, item := range typed {
			typed[index] = expandJSON(item)
		}
	case string:
		trimmed := strings.TrimSpace(typed)
		if len(trimmed) > 1 && (trimmed[0] == '{' || trimmed[0] == '[') {
			if nested, ok := decodeJSON([]byte(trimmed)); ok {
				return expandJSON(nested)
			}
		}
	}
	return value
}
