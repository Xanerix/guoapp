package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"duanjuapp/native/core"
)

const usage = `用法：go run ./cmd/moduletool [选项] <模块目录> <命令> [参数]

命令：
  search <关键词> [分类]   搜索
  catalog [分类]           分类列表，不填为默认分类
  detail <剧 ID>           详情和分集
  play <剧 ID> [集数]      解析播放地址并试读开头，集数默认 1
  <请求 JSON>...           原样发给核心，例如 {"action":"seasons","drama":{"id":"hongguo:1"}}

剧 ID 可以省略站源前缀。数据目录跨次保留，设备注册等状态不会每次重来。

选项：
`

type envelope struct {
	OK    bool            `json:"ok"`
	Data  json.RawMessage `json:"data"`
	Error string          `json:"error"`
	Code  string          `json:"code"`
}

type moduleManifest struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Version string `json:"version"`
}

type tool struct {
	source   string
	raw      bool
	page     int
	sequence int64
	failed   bool
}

func main() {
	flag.Usage = func() {
		fmt.Fprint(os.Stderr, usage)
		flag.PrintDefaults()
	}
	dataFlag := flag.String("data", "", "数据目录，默认在用户缓存目录的 guoapp-moduletool/<模块标识>")
	fresh := flag.Bool("fresh", false, "运行前清空数据目录")
	traceDir := flag.String("trace", "", "把模块发出的每个请求和响应写到这个目录")
	raw := flag.Bool("raw", false, "输出完整 JSON")
	page := flag.Int("page", 1, "search 和 catalog 的页码")
	flag.Parse()
	args := flag.Args()
	if len(args) < 2 {
		flag.Usage()
		os.Exit(2)
	}
	module, err := filepath.Abs(args[0])
	if err != nil {
		fatal(err)
	}
	manifest, err := readManifest(module)
	if err != nil {
		fatal(err)
	}
	data := *dataFlag
	if data == "" {
		cache, err := os.UserCacheDir()
		if err != nil {
			fatal(err)
		}
		data = filepath.Join(cache, "guoapp-moduletool", manifest.ID)
	}
	if *fresh {
		if err := os.RemoveAll(data); err != nil {
			fatal(err)
		}
	}
	if err := installModule(data, module, manifest.ID); err != nil {
		fatal(err)
	}
	logPath := filepath.Join(data, "logs", "app.log")
	logOffset := fileSize(logPath)
	if *traceDir != "" {
		if err := os.MkdirAll(*traceDir, 0o755); err != nil {
			fatal(err)
		}
		core.SetModuleTracer(traceWriter(*traceDir))
	}
	fmt.Fprintf(os.Stderr, "%s %s %s · 数据目录 %s\n", manifest.Name, manifest.ID, manifest.Version, data)
	t := &tool{source: manifest.ID, raw: *raw, page: *page}
	if t.initialize(data) {
		t.run(args[1:])
	}
	printLog(logPath, logOffset)
	if t.failed {
		os.Exit(1)
	}
}

func fatal(err error) {
	fmt.Fprintf(os.Stderr, "错误：%v\n", err)
	os.Exit(2)
}

func readManifest(dir string) (moduleManifest, error) {
	raw, err := os.ReadFile(filepath.Join(dir, "manifest.json"))
	if err != nil {
		return moduleManifest{}, err
	}
	var manifest moduleManifest
	if err := json.Unmarshal(raw, &manifest); err != nil {
		return moduleManifest{}, fmt.Errorf("manifest.json 无效：%w", err)
	}
	if manifest.ID == "" {
		return moduleManifest{}, errors.New("manifest.json 缺少 id")
	}
	return manifest, nil
}

func installModule(data, module, id string) error {
	modules := filepath.Join(data, "modules")
	target := filepath.Join(modules, id)
	if err := os.RemoveAll(target); err != nil {
		return err
	}
	if err := os.MkdirAll(modules, 0o700); err != nil {
		return err
	}
	if err := os.CopyFS(target, os.DirFS(module)); err != nil {
		return err
	}
	removed, _ := json.Marshal([]string{id})
	return os.WriteFile(filepath.Join(modules, ".bundled-removed.json"), removed, 0o600)
}

func fileSize(path string) int64 {
	info, err := os.Stat(path)
	if err != nil {
		return 0
	}
	return info.Size()
}

func (t *tool) call(request map[string]any) (envelope, bool) {
	encoded, err := json.Marshal(request)
	if err != nil {
		fatal(err)
	}
	return t.send(string(encoded))
}

func (t *tool) send(request string) (envelope, bool) {
	response := core.NativeRequest(request)
	var result envelope
	if err := json.Unmarshal([]byte(response), &result); err != nil {
		fmt.Println(response)
		t.failed = true
		return result, false
	}
	if t.raw {
		printJSON([]byte(response))
	}
	if !result.OK {
		t.failed = true
		if result.Code != "" {
			fmt.Fprintf(os.Stderr, "失败（%s）：%s\n", result.Code, result.Error)
		} else {
			fmt.Fprintf(os.Stderr, "失败：%s\n", result.Error)
		}
	}
	return result, result.OK
}

func (t *tool) initialize(data string) bool {
	raw := t.raw
	t.raw = false
	result, ok := t.call(map[string]any{"action": "initialize", "directory": data, "cache": filepath.Join(data, "cache")})
	t.raw = raw
	if !ok {
		return false
	}
	var info struct {
		Sources []struct {
			ID string `json:"id"`
		} `json:"sources"`
	}
	_ = json.Unmarshal(result.Data, &info)
	for _, source := range info.Sources {
		if source.ID == t.source {
			return true
		}
	}
	fmt.Fprintln(os.Stderr, "模块没有加载成功，原因见下方日志")
	t.failed = true
	return false
}

func (t *tool) run(args []string) {
	if strings.HasPrefix(strings.TrimSpace(args[0]), "{") {
		for _, request := range args {
			if result, ok := t.send(request); ok && !t.raw {
				printJSON(result.Data)
			}
		}
		return
	}
	command, rest := args[0], args[1:]
	switch {
	case command == "search" && len(rest) >= 1:
		t.catalog(rest[0], optional(rest, 1))
	case command == "catalog":
		t.catalog("", optional(rest, 0))
	case command == "detail" && len(rest) == 1:
		if detail, ok := t.detail(rest[0]); ok && !t.raw {
			printDetail(detail)
		}
	case command == "play" && len(rest) >= 1:
		episode := 1
		if len(rest) > 1 {
			value, err := strconv.Atoi(rest[1])
			if err != nil || value < 1 {
				fatal(fmt.Errorf("集数无效：%s", rest[1]))
			}
			episode = value
		}
		t.play(rest[0], episode)
	default:
		flag.Usage()
		os.Exit(2)
	}
}

func optional(args []string, index int) string {
	if index < len(args) {
		return args[index]
	}
	return ""
}

func (t *tool) dramaID(id string) string {
	if strings.Contains(id, ":") {
		return id
	}
	return t.source + ":" + id
}
