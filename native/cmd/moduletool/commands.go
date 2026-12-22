package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"text/tabwriter"
	"time"
)

type drama struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	Episodes int    `json:"episodes"`
	Category string `json:"category"`
	Status   string `json:"releaseStatus"`
}

type chapter struct {
	Title    string `json:"title"`
	VideoURL string `json:"videoUrl"`
}

type detailResult struct {
	Drama       json.RawMessage   `json:"drama"`
	RawChapters []json.RawMessage `json:"chapters"`
	Warning     string            `json:"warning"`
}

type plan struct {
	URL          string            `json:"url"`
	DecryptedURL string            `json:"decryptedUrl"`
	Headers      map[string]string `json:"headers"`
	Key          string            `json:"decryptionKey"`
	Quality      int               `json:"quality"`
	Qualities    []int             `json:"qualities"`
	Session      string            `json:"session"`
	RouteIndex   int               `json:"routeIndex"`
	RouteCount   int               `json:"routeCount"`
	ExpiresAt    int64             `json:"expiresAt"`
}

func (t *tool) catalog(query, category string) {
	request := map[string]any{"action": "catalog", "source": t.source, "page": t.page, "category": category}
	if query != "" {
		request["query"] = query
	}
	result, ok := t.call(request)
	if !ok || t.raw {
		return
	}
	var page struct {
		Items   []drama `json:"items"`
		HasMore bool    `json:"hasMore"`
		Warning string  `json:"warning"`
	}
	if err := json.Unmarshal(result.Data, &page); err != nil {
		fatal(err)
	}
	table := tabwriter.NewWriter(os.Stdout, 0, 0, 2, ' ', 0)
	for _, item := range page.Items {
		fmt.Fprintf(table, "%s\t%d 集\t%s\t%s\n", item.ID, item.Episodes, item.Category, item.Title)
	}
	table.Flush()
	summary := fmt.Sprintf("第 %d 页，%d 条", t.page, len(page.Items))
	if page.HasMore {
		summary += fmt.Sprintf("，还有下一页（-page %d）", t.page+1)
	}
	fmt.Println(summary)
	if page.Warning != "" {
		fmt.Printf("提示：%v\n", page.Warning)
	}
}

func (t *tool) detail(id string) (detailResult, bool) {
	result, ok := t.call(map[string]any{"action": "detail", "drama": map[string]any{"id": t.dramaID(id)}})
	if !ok {
		return detailResult{}, false
	}
	var detail detailResult
	if err := json.Unmarshal(result.Data, &detail); err != nil {
		fatal(err)
	}
	return detail, true
}

func printDetail(detail detailResult) {
	var info drama
	_ = json.Unmarshal(detail.Drama, &info)
	fmt.Printf("%s  %s  %d 集  %s  %s\n", info.ID, info.Title, len(detail.RawChapters), info.Category, info.Status)
	table := tabwriter.NewWriter(os.Stdout, 0, 0, 2, ' ', 0)
	for index, raw := range detail.RawChapters {
		if len(detail.RawChapters) > 10 && index == 5 {
			fmt.Fprintf(table, "…\t\t\n")
		}
		if len(detail.RawChapters) > 10 && index >= 5 && index < len(detail.RawChapters)-3 {
			continue
		}
		var item chapter
		_ = json.Unmarshal(raw, &item)
		fmt.Fprintf(table, "%d\t%s\t%s\n", index+1, item.Title, item.VideoURL)
	}
	table.Flush()
	if detail.Warning != "" {
		fmt.Printf("提示：%v\n", detail.Warning)
	}
}

func (t *tool) play(id string, episode int) {
	raw := t.raw
	t.raw = false
	detail, ok := t.detail(id)
	t.raw = raw
	if !ok {
		return
	}
	if episode > len(detail.RawChapters) {
		fmt.Fprintf(os.Stderr, "失败：这部剧只有 %d 集\n", len(detail.RawChapters))
		t.failed = true
		return
	}
	t.sequence++
	result, ok := t.call(map[string]any{
		"action": "resolve", "sequence": t.sequence, "drama": detail.Drama,
		"index": episode, "chapter": detail.RawChapters[episode-1],
	})
	if !ok {
		return
	}
	var playback plan
	if err := json.Unmarshal(result.Data, &playback); err != nil {
		fatal(err)
	}
	defer t.call(map[string]any{"action": "release", "session": playback.Session})
	if !t.raw {
		printPlan(playback)
	}
	target := playback.URL
	if playback.DecryptedURL != "" {
		target = playback.DecryptedURL
	}
	if summary, err := probe(target, playback.Headers); err != nil {
		fmt.Printf("试读失败：%v\n", err)
		t.failed = true
	} else {
		fmt.Printf("试读：%v\n", summary)
	}
}

func printPlan(playback plan) {
	qualities := make([]string, len(playback.Qualities))
	for index, quality := range playback.Qualities {
		qualities[index] = strconv.Itoa(quality)
	}
	fmt.Printf("清晰度 %d（可选 %s），线路 %d/%d\n", playback.Quality, strings.Join(qualities, "、"), playback.RouteIndex+1, playback.RouteCount)
	fmt.Printf("地址：%v\n", playback.URL)
	if playback.DecryptedURL != "" {
		fmt.Printf("解密地址：%v\n", playback.DecryptedURL)
	}
	if playback.Key != "" {
		fmt.Printf("密钥：%v\n", playback.Key)
	}
	if playback.ExpiresAt > 0 {
		fmt.Printf("过期：%v\n", time.UnixMilli(playback.ExpiresAt).Format("2006-01-02 15:04:05"))
	}
}

func probe(address string, headers map[string]string) (string, error) {
	request, err := http.NewRequest(http.MethodGet, address, nil)
	if err != nil {
		return "", err
	}
	for name, value := range headers {
		request.Header.Set(name, value)
	}
	request.Header.Set("Range", "bytes=0-65535")
	client := http.Client{Timeout: 30 * time.Second}
	response, err := client.Do(request)
	if err != nil {
		return "", err
	}
	defer response.Body.Close()
	head, err := io.ReadAll(io.LimitReader(response.Body, 65536))
	if err != nil {
		return "", err
	}
	summary := fmt.Sprintf("HTTP %d，%s，读到 %d 字节", response.StatusCode, response.Header.Get("Content-Type"), len(head))
	if response.StatusCode >= 400 {
		return "", fmt.Errorf("%s：%s", summary, strings.TrimSpace(string(head[:min(len(head), 300)])))
	}
	return summary + "，" + mediaKind(head), nil
}

func mediaKind(head []byte) string {
	switch {
	case len(head) >= 8 && bytes.Equal(head[4:8], []byte("ftyp")):
		return "开头是 MP4（ftyp " + strings.TrimSpace(string(head[8:min(len(head), 12)])) + "）"
	case bytes.HasPrefix(bytes.TrimPrefix(head, []byte("ï»¿")), []byte("#EXTM3U")):
		return "开头是 M3U8 播放列表"
	case len(head) > 0 && head[0] == 0x47:
		return "开头像 MPEG-TS"
	default:
		return fmt.Sprintf("开头不是可识别的媒体：% X", head[:min(len(head), 16)])
	}
}
