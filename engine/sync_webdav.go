package musicflow

import (
	"bytes"
	"context"
	"crypto/md5"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	// DefaultSyncURL is the user's FN Connect WebDAV gateway. It rarely changes,
	// so the login dialog never asks for it; settings still allow editing it.
	DefaultSyncURL = "https://dav.limaoyuan-nas.fnos.net:443"
	// DefaultSyncFolder is created under the WebDAV root on first login.
	DefaultSyncFolder = "MusicFlow"
)

var (
	// davRunMu serialises whole login/sync operations.
	davRunMu sync.Mutex
	// davHTTPMu serialises every individual WebDAV request. FN Connect's
	// WebDAV forwarding returns 401/403 on concurrent requests from the same
	// account; a serial pipe with a small gap avoids that gateway limit.
	davHTTPMu sync.Mutex
	lastDAVAt time.Time
	// davMinInterval is a var so unit tests can run without real sleeps.
	davMinInterval = 120 * time.Millisecond

	syncHTTPClientOnce sync.Once
	syncHTTPClientInst *http.Client
	// syncHTTPClientForTest overrides the client in unit tests.
	syncHTTPClientForTest *http.Client
)

func syncHTTPClient() *http.Client {
	if syncHTTPClientForTest != nil {
		return syncHTTPClientForTest
	}
	syncHTTPClientOnce.Do(func() {
		// Reuse the shared transport: it carries the embedded CA pool and the
		// custom DNS resolver required on Android.
		syncHTTPClientInst = newHTTPClient(30 * time.Second)
	})
	return syncHTTPClientInst
}

type davError struct {
	code string // auth, permission, method_not_allowed, gateway, notfound, conflict, network, http
	msg  string
}

func (e *davError) Error() string { return e.msg }

// syncFolderURL joins a WebDAV base URL with a (possibly nested, possibly
// non-ASCII) relative folder path without double-escaping or losing slashes.
func syncFolderURL(base, folder string) (string, error) {
	base = strings.TrimSpace(base)
	if base == "" {
		base = DefaultSyncURL
	}
	u, err := url.Parse(base)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return "", &davError{code: "url", msg: "同步服务器地址无效"}
	}
	folder = strings.Trim(strings.TrimSpace(folder), "/")
	if folder == "" {
		folder = DefaultSyncFolder
	}
	parts := strings.Split(folder, "/")
	cleanParts := make([]string, 0, len(parts))
	for _, p := range parts {
		if p == "" || p == "." || p == ".." {
			continue
		}
		cleanParts = append(cleanParts, p)
	}
	// Keep u.Path unescaped: url.URL.String() escapes each segment once while
	// preserving "/" separators. Pre-escaping here would double-escape "%".
	basePath := strings.TrimRight(u.Path, "/")
	u.Path = basePath + "/" + strings.Join(cleanParts, "/")
	u.RawPath = ""
	return u.String(), nil
}

func joinURLFile(folderURL, name string) string {
	u, err := url.Parse(folderURL)
	if err != nil {
		return strings.TrimRight(folderURL, "/") + "/" + name
	}
	u.Path = strings.TrimRight(u.Path, "/") + "/" + name
	u.RawPath = ""
	return u.String()
}

// davDo sends one WebDAV request, strictly serialised against every other DAV
// request, handling Basic first and answering a Digest challenge on 401.
func davDo(method, rawURL string, body []byte, headers map[string]string, user, pass string) (int, http.Header, []byte, error) {
	status, hdr, respBody, err := davDoOnce(method, rawURL, body, headers, "Basic "+basicToken(user, pass))
	if err != nil {
		return status, hdr, respBody, err
	}
	if status == http.StatusUnauthorized {
		challenge := hdr.Get("WWW-Authenticate")
		digestParams := findDigestChallenge(hdr.Values("WWW-Authenticate"))
		if digestParams != nil {
			// Keep the first non-empty challenge header readable too; Digest
			// parameters are extracted across all WWW-Authenticate headers.
			_ = challenge
			uri := rawURL
			if u, perr := url.Parse(rawURL); perr == nil {
				uri = u.RequestURI()
			}
			auth := buildDigestHeader(user, pass, method, uri, digestParams)
			status, hdr, respBody, err = davDoOnce(method, rawURL, body, headers, auth)
			if err != nil {
				return status, hdr, respBody, err
			}
		}
	}
	return status, hdr, respBody, nil
}

func basicToken(user, pass string) string {
	return base64.StdEncoding.EncodeToString([]byte(user + ":" + pass))
}

func davDoOnce(method, rawURL string, body []byte, headers map[string]string, authHeader string) (int, http.Header, []byte, error) {
	davHTTPMu.Lock()
	defer davHTTPMu.Unlock()

	if davMinInterval > 0 {
		wait := davMinInterval - time.Since(lastDAVAt)
		if wait > 0 {
			time.Sleep(wait)
		}
	}
	lastDAVAt = time.Now()

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	var reader io.Reader
	if body != nil {
		reader = bytes.NewReader(body)
	}
	req, err := http.NewRequestWithContext(ctx, method, rawURL, reader)
	if err != nil {
		return 0, nil, nil, &davError{code: "url", msg: "同步地址格式错误"}
	}
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	if authHeader != "" {
		req.Header.Set("Authorization", authHeader)
	}
	req.Header.Set("User-Agent", "MusicFlow-Sync")

	resp, err := syncHTTPClient().Do(req)
	if err != nil {
		var ne net.Error
		if errors.As(err, &ne) && ne.Timeout() {
			return 0, nil, nil, &davError{code: "network", msg: "连接飞牛超时，请检查网络或飞牛 FN Connect 是否在线"}
		}
		msg := err.Error()
		if strings.Contains(strings.ToLower(msg), "certificate") {
			return 0, nil, nil, &davError{code: "network", msg: "飞牛 HTTPS 证书校验失败，请检查系统时间或证书配置"}
		}
		return 0, nil, nil, &davError{code: "network", msg: "无法连接到飞牛服务器，请检查网络或确认飞牛远程访问已开启"}
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	if err != nil {
		return resp.StatusCode, resp.Header, nil, &davError{code: "network", msg: "读取飞牛响应中断，请重试"}
	}
	return resp.StatusCode, resp.Header, data, nil
}

// classifyDAVStatus turns a non-2xx response into a specific, actionable error.
// ctxHint is "connect" during login/test or "sync" while syncing.
func classifyDAVStatus(status int, body []byte, ctxHint string) error {
	text := string(body)
	trimmed := strings.TrimSpace(text)
	if status == http.StatusUnauthorized {
		return &davError{code: "auth", msg: "飞牛账户或密码错误，或该账户没有 WebDAV 访问权限"}
	}
	fnConnectDenied := strings.Contains(text, "暂无权限访问该服务") ||
		(strings.Contains(text, "FN Connect") && status == http.StatusForbidden)
	// Go's default router 404 is plain text "404 page not found", not a
	// WebDAV XML error: the gateway never reached a WebDAV handler.
	plainRouter404 := status == http.StatusNotFound && !strings.Contains(trimmed, "<") && strings.Contains(trimmed, "page not found")
	if fnConnectDenied || plainRouter404 {
		return &davError{code: "gateway", msg: "飞牛尚未放行远程 WebDAV（返回 " + strconv.Itoa(status) + "）。请在飞牛「系统设置 → 远程访问 → FN Connect → 高级设置」勾选「允许通过 FN Connect 远程访问 WebDAV 服务」，并确认「文件共享协议 → WebDAV」已开启；刚改开关可等 1–2 分钟让飞牛重连后重试"}
	}
	if status == http.StatusForbidden {
		return &davError{code: "permission", msg: "当前飞牛账户没有同步文件夹的读写权限，请检查文件夹权限与 WebDAV 可见文件夹范围"}
	}
	if status == http.StatusNotFound {
		return &davError{code: "notfound", msg: "找不到飞牛上的同步目录或文件（404），请检查地址与目录名称"}
	}
	if status == http.StatusConflict {
		return &davError{code: "conflict", msg: "同步目录的父目录不存在（409），请检查远端目录设置"}
	}
	if status == http.StatusMethodNotAllowed {
		return &davError{code: "method_not_allowed", msg: "飞牛 WebDAV 不允许在该位置写入或新建文件夹（405）：飞牛的 WebDAV 根目录不能直接写入，请在飞牛「系统设置 → 文件共享协议 → WebDAV」的可见文件夹范围（共享文件夹）中勾选至少一个共享文件夹，并确认当前账户对该文件夹有读写权限"}
	}
	return &davError{code: "http", msg: "飞牛 WebDAV 请求失败（HTTP " + strconv.Itoa(status) + "）"}
}

// ---- Digest auth ----

func findDigestChallenge(headers []string) map[string]string {
	for _, h := range headers {
		// A single header may carry both Digest and Basic challenges; find the
		// Digest scheme and parse its comma-separated parameters.
		idx := strings.Index(strings.ToLower(h), "digest ")
		if idx < 0 {
			continue
		}
		rest := h[idx+len("digest "):]
		// Cut at a following challenge scheme if present (", Basic ").
		if b := strings.Index(strings.ToLower(rest), ", basic "); b >= 0 {
			rest = rest[:b]
		}
		params := parseAuthParams(rest)
		if params["nonce"] != "" {
			return params
		}
	}
	return nil
}

func parseAuthParams(s string) map[string]string {
	out := map[string]string{}
	i := 0
	for i < len(s) {
		for i < len(s) && (s[i] == ',' || s[i] == ' ' || s[i] == '\t') {
			i++
		}
		start := i
		for i < len(s) && s[i] != '=' && s[i] != ',' {
			i++
		}
		if i >= len(s) || s[i] != '=' {
			break
		}
		key := strings.ToLower(strings.TrimSpace(s[start:i]))
		i++ // skip '='
		var val string
		if i < len(s) && s[i] == '"' {
			i++
			var sb strings.Builder
			for i < len(s) {
				if s[i] == '\\' && i+1 < len(s) {
					sb.WriteByte(s[i+1])
					i += 2
					continue
				}
				if s[i] == '"' {
					i++
					break
				}
				sb.WriteByte(s[i])
				i++
			}
			val = sb.String()
		} else {
			vstart := i
			for i < len(s) && s[i] != ',' {
				i++
			}
			val = strings.TrimSpace(s[vstart:i])
		}
		out[key] = val
	}
	return out
}

func hashHex(alg, s string) string {
	if strings.HasPrefix(strings.ToUpper(alg), "SHA-256") {
		sum := sha256.Sum256([]byte(s))
		return hex.EncodeToString(sum[:])
	}
	sum := md5.Sum([]byte(s))
	return hex.EncodeToString(sum[:])
}

func buildDigestHeader(user, pass, method, uri string, p map[string]string) string {
	alg := strings.TrimSpace(p["algorithm"])
	if alg == "" {
		alg = "MD5"
	}
	baseAlg := strings.TrimSuffix(strings.ToUpper(alg), "-SESS")
	realm, nonce := p["realm"], p["nonce"]
	cnonce := randomHex(16)

	ha1 := hashHex(baseAlg, user+":"+realm+":"+pass)
	if strings.HasSuffix(strings.ToUpper(alg), "-SESS") {
		ha1 = hashHex(baseAlg, ha1+":"+nonce+":"+cnonce)
	}
	ha2 := hashHex(baseAlg, method+":"+uri)

	qop := ""
	for _, q := range strings.Split(p["qop"], ",") {
		if strings.TrimSpace(strings.ToLower(q)) == "auth" {
			qop = "auth"
			break
		}
	}

	var sb strings.Builder
	sb.WriteString(`Digest username="` + escapeQuote(user) + `", realm="` + escapeQuote(realm) +
		`", nonce="` + escapeQuote(nonce) + `", uri="` + escapeQuote(uri) + `"`)
	if qop == "auth" {
		nc := "00000001"
		resp := hashHex(baseAlg, ha1+":"+nonce+":"+nc+":"+cnonce+":auth:"+ha2)
		sb.WriteString(`, qop=auth, nc=` + nc + `, cnonce="` + cnonce + `", response="` + resp + `"`)
	} else {
		resp := hashHex(baseAlg, ha1+":"+nonce+":"+ha2)
		sb.WriteString(`, response="` + resp + `"`)
	}
	if p["opaque"] != "" {
		sb.WriteString(`, opaque="` + escapeQuote(p["opaque"]) + `"`)
	}
	if alg != "" {
		sb.WriteString(`, algorithm=` + alg)
	}
	return sb.String()
}

func escapeQuote(s string) string {
	return strings.ReplaceAll(strings.ReplaceAll(s, `\`, `\\`), `"`, `\"`)
}

func randomHex(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return fmt.Sprintf("%x", time.Now().UnixNano())
	}
	return hex.EncodeToString(b)
}

// ---- PROPFIND / MKCOL / GET / PUT ----

const propfindBody = `<?xml version="1.0" encoding="utf-8"?>` +
	`<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getetag/></d:prop></d:propfind>`

type davProp struct {
	ETag       string
	IsDir      bool
	StatusCode int
	Found      bool
}

func propfindDepth0(folderURL, user, pass string) (*davProp, error) {
	status, _, body, err := davDo("PROPFIND", folderURL, []byte(propfindBody), map[string]string{
		"Depth":        "0",
		"Content-Type": "application/xml; charset=utf-8",
	}, user, pass)
	if err != nil {
		return nil, err
	}
	if status != 207 && status != 200 {
		return nil, classifyDAVStatus(status, body, "connect")
	}
	p := parsePropfindResponse(body)
	// Some servers answer 207 with a single 404 propstat instead of HTTP 404.
	if !p.Found {
		return nil, &davError{code: "notfound", msg: "找不到飞牛上的同步目录或文件（404），请检查地址与目录名称"}
	}
	return p, nil
}

func parsePropfindResponse(body []byte) *davProp {
	type propInner struct {
		ResourceType struct {
			Collection *struct{} `xml:"collection"`
		} `xml:"resourcetype"`
		GetETag string `xml:"getetag"`
	}
	type propStat struct {
		Prop   propInner `xml:"prop"`
		Status string    `xml:"status"`
	}
	type response struct {
		PropStats []propStat `xml:"propstat"`
	}
	var root struct {
		Responses []response `xml:"response"`
	}
	out := &davProp{}
	if err := xml.Unmarshal(body, &root); err != nil {
		return out
	}
	for _, r := range root.Responses {
		for _, ps := range r.PropStats {
			// Only propstats with HTTP 200 carry actual values; a 404 propstat
			// returns an empty prop block and an "HTTP/1.1 404" status string.
			if ps.Status != "" && !strings.Contains(ps.Status, " 200 ") {
				continue
			}
			out.Found = true
			if ps.Prop.GetETag != "" {
				out.ETag = ps.Prop.GetETag
			}
			if ps.Prop.ResourceType.Collection != nil {
				out.IsDir = true
			}
		}
	}
	return out
}

func mkcol(urlStr, user, pass string) error {
	status, _, body, err := davDo("MKCOL", urlStr, nil, nil, user, pass)
	if err != nil {
		return err
	}
	if status == 201 || status == 200 || status == 204 {
		return nil
	}
	if status == 405 {
		// RFC 4918 uses 405 for "collection already exists", but fnOS's virtual
		// WebDAV root also answers 405 for forbidden MKCOL requests. Verify the
		// collection actually exists before treating 405 as success.
		if p, perr := propfindDepth0(urlStr, user, pass); perr == nil && p != nil && p.IsDir {
			return nil
		}
	}
	return classifyDAVStatus(status, body, "connect")
}

// listChildCollections lists direct child collection names under baseURL via
// PROPFIND Depth: 1. Names are returned decoded (suitable for syncFolderURL).
func listChildCollections(baseURL, user, pass string) ([]string, error) {
	body := []byte(`<?xml version="1.0" encoding="utf-8"?>` +
		`<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/></d:prop></d:propfind>`)
	status, _, respBody, err := davDo("PROPFIND", baseURL, body, map[string]string{
		"Depth":        "1",
		"Content-Type": "application/xml; charset=utf-8",
	}, user, pass)
	if err != nil {
		return nil, err
	}
	if status != 207 && status != 200 {
		return nil, classifyDAVStatus(status, respBody, "connect")
	}

	type propStat struct {
		Status string `xml:"status"`
		Prop   struct {
			ResourceType struct {
				Collection *struct{} `xml:"collection"`
			} `xml:"resourcetype"`
		} `xml:"prop"`
	}
	var root struct {
		Responses []struct {
			Href      string     `xml:"href"`
			PropStats []propStat `xml:"propstat"`
		} `xml:"response"`
	}
	if err := xml.Unmarshal(respBody, &root); err != nil {
		return nil, &davError{code: "http", msg: "解析飞牛目录列表失败"}
	}

	bu, err := url.Parse(baseURL)
	if err != nil {
		return nil, &davError{code: "url", msg: "同步服务器地址无效"}
	}
	basePath := strings.TrimRight(bu.Path, "/")
	seen := map[string]bool{}
	var out []string
	for _, r := range root.Responses {
		isDir := false
		for _, ps := range r.PropStats {
			if ps.Status != "" && !strings.Contains(ps.Status, " 200 ") {
				continue
			}
			if ps.Prop.ResourceType.Collection != nil {
				isDir = true
			}
		}
		if !isDir || strings.TrimSpace(r.Href) == "" {
			continue
		}
		hu, herr := url.Parse(strings.TrimSpace(r.Href))
		if herr != nil {
			continue
		}
		p := strings.TrimRight(hu.Path, "/")
		if p == "" || p == basePath {
			continue // skip the root/base collection itself
		}
		rel := strings.TrimPrefix(p, basePath+"/")
		if rel == p || rel == "" || strings.Contains(rel, "/") {
			continue // only direct children of baseURL
		}
		if strings.HasPrefix(rel, ".") || seen[rel] {
			continue
		}
		seen[rel] = true
		out = append(out, rel)
	}
	sort.Strings(out)
	return out, nil
}

// ensureSyncFolder makes sure folderURL exists. When a nested parent folder is
// missing (MKCOL -> 409) it creates the parent chain first.
func ensureSyncFolder(folderURL, user, pass string) error {
	return ensureSyncFolderDepth(folderURL, user, pass, 0)
}

func ensureSyncFolderDepth(folderURL, user, pass string, depth int) error {
	p, err := propfindDepth0(folderURL, user, pass)
	if err == nil {
		if p != nil && !p.IsDir && p.ETag != "" {
			// A file exists at that path; treat as unusable folder.
			return &davError{code: "notdir", msg: "飞牛上的同名路径是文件而不是文件夹，请更换同步目录名称"}
		}
		return nil
	}
	var de *davError
	if !errors.As(err, &de) || de.code != "notfound" {
		return err
	}

	merr := mkcol(folderURL, user, pass)
	if merr != nil {
		var me *davError
		if errors.As(merr, &me) && me.code == "conflict" && depth < 8 {
			parent, ok := parentCollectionURL(folderURL)
			if ok {
				if perr := ensureSyncFolderDepth(parent, user, pass, depth+1); perr != nil {
					return perr
				}
				merr = mkcol(folderURL, user, pass)
			}
		}
		if merr != nil {
			// Another client may have created it concurrently (405/409): re-check.
			if p2, perr := propfindDepth0(folderURL, user, pass); perr == nil && p2 != nil && p2.IsDir {
				return nil
			}
			return merr
		}
	}
	return nil
}

func parentCollectionURL(raw string) (string, bool) {
	u, err := url.Parse(raw)
	if err != nil {
		return "", false
	}
	segments := strings.Split(strings.Trim(u.Path, "/"), "/")
	if len(segments) <= 1 || (len(segments) == 1 && segments[0] == "") {
		return "", false // parent is WebDAV root, never MKCOL the root itself
	}
	parentPath := "/" + strings.Join(segments[:len(segments)-1], "/")
	u.Path = parentPath
	u.RawPath = ""
	return u.String(), true
}

func davGetFile(fileURL, user, pass string) ([]byte, string, error) {
	status, hdr, body, err := davDo("GET", fileURL, nil, nil, user, pass)
	if err != nil {
		return nil, "", err
	}
	if status == 404 {
		return nil, "", nil
	}
	if status != 200 {
		return nil, "", classifyDAVStatus(status, body, "sync")
	}
	return body, hdr.Get("ETag"), nil
}

// davPutFile uploads data. When etag is non-empty it sends If-Match so two
// devices cannot silently overwrite each other; returns the new ETag if given.
func davPutFile(fileURL string, data []byte, etag string, user, pass string) (string, error) {
	headers := map[string]string{"Content-Type": "application/json; charset=utf-8"}
	if etag != "" {
		headers["If-Match"] = etag
	}
	status, hdr, body, err := davDo("PUT", fileURL, data, headers, user, pass)
	if err != nil {
		return "", err
	}
	if status == http.StatusPreconditionFailed {
		return "", &davError{code: "precondition", msg: "远端数据已被另一台设备更新，正在重新合并"}
	}
	if status == http.StatusBadRequest || status == 501 {
		// Server rejected If-Match itself: retry once without it. The
		// read-after-write check in the sync loop still catches lost updates.
		if etag != "" {
			delete(headers, "If-Match")
			status, hdr, body, err = davDo("PUT", fileURL, data, headers, user, pass)
			if err != nil {
				return "", err
			}
		}
	}
	if status != 200 && status != 201 && status != 204 {
		return "", classifyDAVStatus(status, body, "sync")
	}
	return hdr.Get("ETag"), nil
}
