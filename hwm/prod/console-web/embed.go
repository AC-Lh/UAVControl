// Package consoleweb 是方案 B 的管理端：内嵌到 hwm-server 单 exe 中的 Web 管理界面。
// 静态资源通过 go:embed 编入二进制，无需外部 CDN/Node 构建链；页面通过同源 /api/v1 访问服务端。
package consoleweb

import (
	"bytes"
	"compress/gzip"
	"embed"
	"io/fs"
	"mime"
	"net/http"
	"path"
	"strconv"
	"strings"
)

//go:embed static
var assets embed.FS

// csp 仅允许加载内嵌资源；style-src 允许内联样式属性（模板中少量行内 style 用于动态宽度/位置）。
const csp = "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; " +
	"img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"

type staticAsset struct {
	body  []byte
	gz    []byte
	ctype string
}

var (
	servedAssets = loadAssets()
	handler      = newHandler()
)

func loadAssets() map[string]staticAsset {
	sub, err := fs.Sub(assets, "static")
	if err != nil {
		panic(err)
	}
	entries, err := fs.ReadDir(sub, ".")
	if err != nil {
		panic(err)
	}
	out := make(map[string]staticAsset, len(entries))
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		data, err := fs.ReadFile(sub, entry.Name())
		if err != nil {
			panic(err)
		}
		a := staticAsset{body: data, ctype: contentTypeFor(entry.Name())}
		if strings.HasSuffix(entry.Name(), ".html") || strings.HasSuffix(entry.Name(), ".css") ||
			strings.HasSuffix(entry.Name(), ".js") {
			a.gz = gzipBytes(data)
		}
		out[entry.Name()] = a
	}
	return out
}

func gzipBytes(data []byte) []byte {
	var buf bytes.Buffer
	zw, err := gzip.NewWriterLevel(&buf, gzip.BestCompression)
	if err != nil {
		return nil
	}
	if _, err := zw.Write(data); err != nil {
		return nil
	}
	if err := zw.Close(); err != nil {
		return nil
	}
	return buf.Bytes()
}

func contentTypeFor(name string) string {
	switch path.Ext(name) {
	case ".html":
		return "text/html; charset=utf-8"
	case ".css":
		return "text/css; charset=utf-8"
	case ".js":
		return "text/javascript; charset=utf-8"
	}
	if ct := mime.TypeByExtension(path.Ext(name)); ct != "" {
		return ct
	}
	return "application/octet-stream"
}

func newHandler() http.Handler {
	index, ok := servedAssets["index.html"]
	if !ok {
		panic("console-web: index.html missing from embedded assets")
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("X-Frame-Options", "DENY")
		h.Set("Referrer-Policy", "no-referrer")
		h.Set("Content-Security-Policy", csp)
		h.Set("Cache-Control", "no-cache")
		h.Set("Vary", "Accept-Encoding")
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			h.Set("Allow", "GET, HEAD")
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		clean := path.Clean("/" + r.URL.Path)
		if strings.HasPrefix(clean, "/api/") || clean == "/api" {
			http.NotFound(w, r)
			return
		}
		var asset staticAsset
		if clean == "/" || clean == "/index.html" {
			asset = index
		} else {
			name := strings.TrimPrefix(clean, "/")
			if name == "favicon.ico" {
				http.NotFound(w, r)
				return
			}
			if a, found := servedAssets[name]; found {
				asset = a
			} else {
				// 前端使用 hash 路由；其余非 API 路径回退到首页，便于直接访问/刷新。
				asset = index
			}
		}
		serveAsset(w, r, asset)
	})
}

func serveAsset(w http.ResponseWriter, r *http.Request, a staticAsset) {
	w.Header().Set("Content-Type", a.ctype)
	if len(a.gz) > 0 && strings.Contains(strings.ToLower(r.Header.Get("Accept-Encoding")), "gzip") {
		w.Header().Set("Content-Encoding", "gzip")
		w.Header().Set("Content-Length", strconv.Itoa(len(a.gz)))
		w.WriteHeader(http.StatusOK)
		if r.Method == http.MethodHead {
			return
		}
		_, _ = w.Write(a.gz)
		return
	}
	w.Header().Set("Content-Length", strconv.Itoa(len(a.body)))
	w.WriteHeader(http.StatusOK)
	if r.Method == http.MethodHead {
		return
	}
	_, _ = w.Write(a.body)
}

// Handler 返回内嵌 Web 管理端的 HTTP 处理器（静态资源 + SPA 回退 + gzip）。
func Handler() http.Handler { return handler }
