package musicflow

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/guohuiyuan/music-lib/kugou"
	"github.com/guohuiyuan/music-lib/kuwo"
	"github.com/guohuiyuan/music-lib/migu"
	"github.com/guohuiyuan/music-lib/model"
	"github.com/guohuiyuan/music-lib/netease"
	"github.com/guohuiyuan/music-lib/qq"
	"github.com/guohuiyuan/music-lib/utils"
)

// Wide search.
//
// music-lib's Search() wrappers are hard-wired to one small page per platform
// (netease 10, kugou 10, kuwo 10, migu 10, qq 20) and QQ's musicu endpoint now
// answers 2001 for every keyword, so "search everything" returned ~25 merged
// rows and silently lost a whole platform. The functions here ask the same
// upstream APIs for a bigger page and use QQ's legacy search CGI, which still
// works.
//
// Everything is converted to model.Song so it flows through the existing
// resolve, lyric, cover and merge code unchanged: the Extra keys each platform
// needs for playback and lyrics are filled in exactly as the library does.

const (
	// SongSearchPageSize is how many tracks each platform is asked for per
	// page. A wider page costs the same single request per platform, so this
	// is the cheapest way to make one page feel like a real music app.
	SongSearchPageSize = 50

	// neteaseSearchPageSize is netease's per-page count. Its eapi endpoint
	// accepts 100, which halves the round trips when paging.
	neteaseSearchPageSize = 100

	// MaxSearchPages bounds how deep a client can page. Every page is five
	// upstream requests, so this keeps a runaway scroll from hammering the
	// platforms while still covering an artist's whole catalogue.
	MaxSearchPages = 12

	// wideHTTPTimeout bounds one platform request. Search fans out across five
	// platforms concurrently, so the whole response still lands inside the
	// caller's timeout even when one platform is slow.
	wideHTTPTimeout = 6 * time.Second
)

var (
	wideUA    = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
	htmlTagRe = regexp.MustCompile(`<[^>]*>`)
)

// wideGet fetches a URL through the shared transport so DNS and TLS behave the
// same on Android as on desktop.
func wideGet(rawURL string, headers map[string]string) ([]byte, error) {
	req, err := http.NewRequest(http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", wideUA)
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := newHTTPClient(wideHTTPTimeout).Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("http %d", resp.StatusCode)
	}
	return io.ReadAll(io.LimitReader(resp.Body, 8<<20))
}

// cleanHTMLText strips the <em> highlight tags platforms put in search names.
func cleanHTMLText(s string) string {
	s = strings.TrimSpace(s)
	if !strings.Contains(s, "<") {
		return s
	}
	return strings.TrimSpace(htmlTagRe.ReplaceAllString(s, ""))
}

// ---------- netease ----------

// neteaseWideSongs queries the eapi cloudsearch endpoint used by the library
// but with a page size that is actually useful. It goes through the library's
// own eapi signer, so the request is identical to the one that already works —
// only the limit changes. [page] is 1-based; netease pages by offset.
func neteaseWideSongs(keyword string, page int) ([]model.Song, error) {
	if page < 1 {
		page = 1
	}
	payload, err := json.Marshal(map[string]interface{}{
		"s": keyword, "type": 1, "offset": (page - 1) * neteaseSearchPageSize,
		"limit": neteaseSearchPageSize,
	})
	if err != nil {
		return nil, err
	}
	form := url.Values{}
	form.Set("params", netease.EncryptEApi(netease.SearchAPI, string(payload)))

	body, err := utils.Post(netease.SearchAPI, strings.NewReader(form.Encode()),
		utils.WithHeader("Referer", netease.Referer),
		utils.WithHeader("Content-Type", "application/x-www-form-urlencoded"),
	)
	if err != nil {
		return nil, err
	}

	var resp struct {
		Code   int `json:"code"`
		Result struct {
			Songs []struct {
				ID   int    `json:"id"`
				Name string `json:"name"`
				Ar   []struct {
					Name string `json:"name"`
				} `json:"ar"`
				Al struct {
					Name   string `json:"name"`
					PicURL string `json:"picUrl"`
				} `json:"al"`
				Dt        int `json:"dt"`
				Privilege struct {
					Fl int `json:"fl"`
				} `json:"privilege"`
				H struct {
					Size int64 `json:"size"`
				} `json:"h"`
				M struct {
					Size int64 `json:"size"`
				} `json:"m"`
				L struct {
					Size int64 `json:"size"`
				} `json:"l"`
			} `json:"songs"`
		} `json:"result"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("netease search json: %w", err)
	}
	if resp.Code != 200 {
		return nil, fmt.Errorf("netease search code %d", resp.Code)
	}

	out := make([]model.Song, 0, len(resp.Result.Songs))
	for _, it := range resp.Result.Songs {
		// Unlike the library we keep rows whose free level is 0: they are valid
		// metadata, and the other platforms can still serve the audio.
		artists := make([]string, 0, len(it.Ar))
		for _, a := range it.Ar {
			if v := strings.TrimSpace(a.Name); v != "" {
				artists = append(artists, v)
			}
		}
		duration := it.Dt / 1000
		size := it.L.Size
		switch {
		case it.H.Size > 0:
			size = it.H.Size
		case it.M.Size > 0:
			size = it.M.Size
		}
		bitrate := 128
		if duration > 0 && size > 0 {
			bitrate = int(size * 8 / 1000 / int64(duration))
		}
		id := strconv.Itoa(it.ID)
		out = append(out, model.Song{
			Source:   "netease",
			ID:       id,
			Name:     strings.TrimSpace(it.Name),
			Artist:   strings.Join(artists, "、"),
			Album:    strings.TrimSpace(it.Al.Name),
			Duration: duration,
			Size:     size,
			Bitrate:  bitrate,
			Cover:    it.Al.PicURL,
			Link:     fmt.Sprintf("https://music.163.com/#/song?id=%d", it.ID),
			Extra:    map[string]string{"song_id": id},
		})
	}
	return out, nil
}

// ---------- kugou ----------

// kugouWideSongs asks kugou's v2 search for one page. The field mapping
// mirrors the library's kugou.Search so kugou.GetDownloadURL / GetLyrics get
// the hashes they expect in Extra.
//
// Kugou occasionally answers page 2 with an empty list under a random
// X-Forwarded-For, so an empty page is retried once with a fresh address.
func kugouWideSongs(keyword string, page int) ([]model.Song, error) {
	if page < 1 {
		page = 1
	}
	var lastErr error
	for attempt := 0; attempt < 2; attempt++ {
		list, err := kugouWideSongsPage(keyword, page)
		if err == nil && len(list) > 0 {
			return list, nil
		}
		lastErr = err
	}
	if lastErr != nil {
		return nil, lastErr
	}
	return []model.Song{}, nil
}

func kugouWideSongsPage(keyword string, page int) ([]model.Song, error) {
	params := url.Values{}
	params.Set("keyword", keyword)
	params.Set("platform", "WebFilter")
	params.Set("format", "json")
	params.Set("page", strconv.Itoa(page))
	params.Set("pagesize", strconv.Itoa(SongSearchPageSize))
	params.Set("userid", "-1")
	params.Set("clientver", "")
	params.Set("tag", "em")
	params.Set("filter", "2")
	params.Set("iscorrection", "1")
	params.Set("privilege_filter", "0")
	params.Set("_", strconv.FormatInt(time.Now().UnixMilli(), 10))

	body, err := wideGet("http://songsearch.kugou.com/song_search_v2?"+params.Encode(), map[string]string{
		"User-Agent":      "Mozilla/5.0 (Linux; Android 10; SM-G981B) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/80.0.3987.162 Mobile Safari/537.36",
		"X-Forwarded-For": utils.RandomChinaIP(),
	})
	if err != nil {
		return nil, err
	}

	var resp struct {
		Data struct {
			Lists []struct {
				SongName    string      `json:"SongName"`
				SingerName  string      `json:"SingerName"`
				AlbumName   string      `json:"AlbumName"`
				AlbumID     string      `json:"AlbumID"`
				Audioid     interface{} `json:"Audioid"`
				Duration    int         `json:"Duration"`
				FileHash    string      `json:"FileHash"`
				SQFileHash  string      `json:"SQFileHash"`
				HQFileHash  string      `json:"HQFileHash"`
				ResFileHash string      `json:"ResFileHash"`
				MvHash      string      `json:"MvHash"`
				SQFileSize  int64       `json:"SQFileSize"`
				HQFileSize  int64       `json:"HQFileSize"`
				ResFileSize int64       `json:"ResFileSize"`
				FileSize    interface{} `json:"FileSize"`
				Image       string      `json:"Image"`
				Privilege   int         `json:"Privilege"`
				TransParam  struct {
					Ogg320Hash     string `json:"ogg_320_hash"`
					Ogg128Hash     string `json:"ogg_128_hash"`
					Ogg320FileSize int64  `json:"ogg_320_filesize"`
					Ogg128FileSize int64  `json:"ogg_128_filesize"`
				} `json:"trans_param"`
			} `json:"lists"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("kugou search json: %w", err)
	}

	out := make([]model.Song, 0, len(resp.Data.Lists))
	for _, it := range resp.Data.Lists {
		hash := firstNonEmpty(it.FileHash, it.SQFileHash, it.HQFileHash, it.ResFileHash,
			it.TransParam.Ogg320Hash, it.TransParam.Ogg128Hash)
		if hash == "" {
			continue
		}
		size := anyInt64(it.FileSize)
		switch hash {
		case it.SQFileHash:
			if it.SQFileSize > 0 {
				size = it.SQFileSize
			}
		case it.HQFileHash:
			if it.HQFileSize > 0 {
				size = it.HQFileSize
			}
		case it.ResFileHash:
			if it.ResFileSize > 0 {
				size = it.ResFileSize
			}
		case it.TransParam.Ogg320Hash:
			if it.TransParam.Ogg320FileSize > 0 {
				size = it.TransParam.Ogg320FileSize
			}
		case it.TransParam.Ogg128Hash:
			if it.TransParam.Ogg128FileSize > 0 {
				size = it.TransParam.Ogg128FileSize
			}
		}
		bitrate := 0
		if it.Duration > 0 && size > 0 {
			bitrate = int(size * 8 / 1000 / int64(it.Duration))
		}
		out = append(out, model.Song{
			Source:   "kugou",
			ID:       hash,
			Name:     cleanHTMLText(it.SongName),
			Artist:   cleanHTMLText(it.SingerName),
			Album:    cleanHTMLText(it.AlbumName),
			AlbumID:  it.AlbumID,
			Duration: it.Duration,
			Size:     size,
			Bitrate:  bitrate,
			Cover:    strings.Replace(it.Image, "{size}", "240", 1),
			Link:     fmt.Sprintf("https://www.kugou.com/song/#hash=%s", hash),
			Extra: map[string]string{
				"hash":           hash,
				"ogg_320_hash":   it.TransParam.Ogg320Hash,
				"ogg_128_hash":   it.TransParam.Ogg128Hash,
				"sq_hash":        it.SQFileHash,
				"file_hash":      it.FileHash,
				"res_hash":       it.ResFileHash,
				"hq_hash":        it.HQFileHash,
				"mv_hash":        it.MvHash,
				"album_id":       it.AlbumID,
				"album_audio_id": formatAnyString(it.Audioid),
				"privilege":      strconv.Itoa(it.Privilege),
			},
		})
	}
	return out, nil
}

// ---------- kuwo ----------

// kuwoWideSongs uses kuwo's search endpoint with a larger rn. The library asks
// for 10 and additionally drops rows whose bitSwitch is 0, which is why kuwo
// usually contributed only a row or two. [page] is 1-based; kuwo's pn is
// 0-based.
func kuwoWideSongs(keyword string, page int) ([]model.Song, error) {
	if page < 1 {
		page = 1
	}
	params := url.Values{}
	params.Set("vipver", "1")
	params.Set("client", "kt")
	params.Set("ft", "music")
	params.Set("cluster", "0")
	params.Set("strategy", "2012")
	params.Set("encoding", "utf8")
	params.Set("rformat", "json")
	params.Set("mobi", "1")
	params.Set("issubtitle", "1")
	params.Set("show_copyright_off", "1")
	params.Set("pn", strconv.Itoa(page-1))
	params.Set("rn", strconv.Itoa(SongSearchPageSize))
	params.Set("all", keyword)

	body, err := wideGet("http://www.kuwo.cn/search/searchMusicBykeyWord?"+params.Encode(), map[string]string{
		"X-Forwarded-For": utils.RandomChinaIP(),
	})
	if err != nil {
		return nil, err
	}

	var resp struct {
		AbsList []struct {
			MusicRID string `json:"MUSICRID"`
			SongName string `json:"SONGNAME"`
			Artist   string `json:"ARTIST"`
			Album    string `json:"ALBUM"`
			Duration string `json:"DURATION"`
			HtsMVPic string `json:"hts_MVPIC"`
			MInfo    string `json:"MINFO"`
		} `json:"abslist"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("kuwo search json: %w", err)
	}

	out := make([]model.Song, 0, len(resp.AbsList))
	for _, it := range resp.AbsList {
		rid := strings.TrimPrefix(strings.TrimSpace(it.MusicRID), "MUSIC_")
		if rid == "" {
			continue
		}
		duration, _ := strconv.Atoi(it.Duration)
		out = append(out, model.Song{
			Source:   "kuwo",
			ID:       rid,
			Name:     strings.TrimSpace(it.SongName),
			Artist:   strings.TrimSpace(it.Artist),
			Album:    strings.TrimSpace(it.Album),
			Duration: duration,
			Size:     kuwoMInfoSize(it.MInfo),
			Bitrate:  kuwoMInfoBitrate(it.MInfo),
			Cover:    it.HtsMVPic,
			Link:     fmt.Sprintf("http://www.kuwo.cn/play_detail/%s", rid),
			Extra:    map[string]string{"rid": rid},
		})
	}
	return out, nil
}

// kuwoMInfoSize / kuwoMInfoBitrate parse kuwo's
// "format:mp3,bitrate:320,size:9.6mb;..." string the same way music-lib does,
// so the bitrate column in the UI keeps matching.
func kuwoMInfoSize(minfo string) int64 {
	best := int64(0)
	for _, kv := range kuwoMInfoParts(minfo) {
		mb, _ := strconv.ParseFloat(strings.TrimSuffix(strings.ToLower(kv["size"]), "mb"), 64)
		if size := int64(mb * 1024 * 1024); size > best {
			best = size
		}
	}
	return best
}

func kuwoMInfoBitrate(minfo string) int {
	parts := kuwoMInfoParts(minfo)
	for _, want := range []string{"128", "320"} {
		for _, kv := range parts {
			if kv["format"] == "mp3" && kv["bitrate"] == want {
				v, _ := strconv.Atoi(want)
				return v
			}
		}
	}
	for _, kv := range parts {
		if kv["format"] == "flac" {
			if v, _ := strconv.Atoi(kv["bitrate"]); v > 0 {
				return v
			}
			return 800
		}
	}
	return 128
}

func kuwoMInfoParts(minfo string) []map[string]string {
	if strings.TrimSpace(minfo) == "" {
		return nil
	}
	var out []map[string]string
	for _, part := range strings.Split(minfo, ";") {
		kv := map[string]string{}
		for _, attr := range strings.Split(part, ",") {
			if pair := strings.SplitN(attr, ":", 2); len(pair) == 2 {
				kv[pair[0]] = pair[1]
			}
		}
		if kv["size"] != "" {
			out = append(out, kv)
		}
	}
	return out
}

// ---------- migu ----------

// miguWideSongs asks migu's search for one page. Migu caps a page at 20
// server-side, so anything larger is requested but only 20 come back; depth
// comes from pageNo instead.
func miguWideSongs(keyword string, page int) ([]model.Song, error) {
	if page < 1 {
		page = 1
	}
	params := url.Values{}
	params.Set("ua", "Android_migu")
	params.Set("version", "5.0.1")
	params.Set("text", keyword)
	params.Set("pageNo", strconv.Itoa(page))
	params.Set("pageSize", "20")
	params.Set("searchSwitch", `{"song":1,"album":0,"singer":0,"tagSong":0,"mvSong":0,"songlist":0,"bestShow":1}`)

	body, err := wideGet("http://pd.musicapp.migu.cn/MIGUM2.0/v1.0/content/search_all.do?"+params.Encode(), map[string]string{
		"User-Agent": "Android_migu/7.41.13 okhttp/3.12.13",
		"Referer":    "https://music.migu.cn/",
	})
	if err != nil {
		return nil, err
	}

	var resp struct {
		SongResultData struct {
			Result []miguWideSong `json:"result"`
		} `json:"songResultData"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("migu search json: %w", err)
	}

	out := make([]model.Song, 0, len(resp.SongResultData.Result))
	for _, it := range resp.SongResultData.Result {
		if s := it.toModel(); s != nil {
			out = append(out, *s)
		}
	}
	return out, nil
}

// miguWideSong mirrors the fields migu's search returns. The library's own
// item type is unexported in a usable shape, so the conversion to model.Song
// is repeated here, including the content_id / resource_type / format_type
// triple that migu's download and lyric endpoints require.
type miguWideSong struct {
	ID              string `json:"id"`
	Name            string `json:"name"`
	SongName        string `json:"songName"`
	SongID          string `json:"songId"`
	AlbumID         string `json:"albumId"`
	Album           string `json:"album"`
	Singer          string `json:"singer"`
	ContentID       string `json:"contentId"`
	CopyrightID     string `json:"copyrightId"`
	ChargeAuditions string `json:"chargeAuditions"`
	Duration        int    `json:"duration"`
	Img1            string `json:"img1"`
	Img2            string `json:"img2"`
	Img3            string `json:"img3"`
	Singers         []struct {
		Name string `json:"name"`
	} `json:"singers"`
	Albums []struct {
		Name string `json:"name"`
	} `json:"albums"`
	ImgItems []struct {
		Img string `json:"img"`
	} `json:"imgItems"`
	AlbumImgs []struct {
		Img string `json:"img"`
	} `json:"albumImgs"`
	NewRateFormats []miguWideFormat `json:"newRateFormats"`
	RateFormats    []miguWideFormat `json:"rateFormats"`
	AudioFormats   []miguWideFormat `json:"audioFormats"`
}

type miguWideFormat struct {
	FormatType   string `json:"formatType"`
	ResourceType string `json:"resourceType"`
	Size         string `json:"size"`
	AndroidSize  string `json:"androidSize"`
	ISize        string `json:"iSize"`
	ASize        string `json:"aSize"`
	FileType     string `json:"fileType"`
	AndroidType  string `json:"androidFileType"`
	Price        string `json:"price"`
}

// toModel converts one migu row, picking the best available format the way the
// library does (SQ > HQ > PQ ...).
func (it miguWideSong) toModel() *model.Song {
	formats := append([]miguWideFormat{}, it.NewRateFormats...)
	formats = append(formats, it.RateFormats...)
	formats = append(formats, it.AudioFormats...)

	bestRank := -1
	var best miguWideFormat
	bestSize := int64(0)
	seen := map[string]bool{}
	for _, f := range formats {
		key := strings.ToUpper(f.FormatType) + "|" + f.ResourceType
		if key == "|" || seen[key] {
			continue
		}
		seen[key] = true
		size, _ := strconv.ParseInt(firstNonEmpty(f.AndroidSize, f.ASize, f.Size, f.ISize), 10, 64)
		rank := miguFormatRank(f.FormatType)
		if rank > bestRank || (rank == bestRank && size > bestSize) {
			bestRank, best, bestSize = rank, f, size
		}
	}
	if best.FormatType == "" {
		return nil
	}

	name := firstNonEmpty(it.Name, it.SongName)
	if name == "" {
		return nil
	}
	album := strings.TrimSpace(it.Album)
	if len(it.Albums) > 0 && strings.TrimSpace(it.Albums[0].Name) != "" {
		album = strings.TrimSpace(it.Albums[0].Name)
	}
	artists := make([]string, 0, len(it.Singers)+1)
	for _, a := range it.Singers {
		if v := strings.TrimSpace(a.Name); v != "" {
			artists = append(artists, v)
		}
	}
	if len(artists) == 0 {
		if v := strings.TrimSpace(it.Singer); v != "" {
			artists = append(artists, v)
		}
	}

	cover := ""
	for _, group := range [][]struct {
		Img string `json:"img"`
	}{it.ImgItems, it.AlbumImgs} {
		for _, img := range group {
			if v := strings.TrimSpace(img.Img); v != "" {
				cover = v
				break
			}
		}
		if cover != "" {
			break
		}
	}
	if cover == "" {
		cover = firstNonEmpty(it.Img1, it.Img2, it.Img3)
	}
	if strings.HasPrefix(cover, "//") {
		cover = "https:" + cover
	}

	bitrate := 0
	if it.Duration > 0 && bestSize > 0 {
		bitrate = int(bestSize * 8 / 1000 / int64(it.Duration))
	}
	extra := map[string]string{
		"content_id":    it.ContentID,
		"resource_type": best.ResourceType,
		"format_type":   best.FormatType,
	}
	if it.CopyrightID != "" {
		extra["copyright_id"] = it.CopyrightID
	}
	if it.SongID != "" {
		extra["song_id"] = it.SongID
	}
	if it.AlbumID != "" {
		extra["album_id"] = it.AlbumID
	}

	return &model.Song{
		Source:   "migu",
		ID:       fmt.Sprintf("%s|%s|%s", it.ContentID, best.ResourceType, best.FormatType),
		Name:     name,
		Artist:   strings.Join(artists, " / "),
		Album:    album,
		Size:     bestSize,
		Duration: it.Duration,
		Bitrate:  bitrate,
		Cover:    cover,
		Ext:      firstNonEmpty(best.AndroidType, best.FileType),
		Link:     fmt.Sprintf("https://music.migu.cn/v3/music/song/%s", firstNonEmpty(it.ContentID, it.CopyrightID)),
		Extra:    extra,
		IsVIP:    it.ChargeAuditions == "1",
	}
}

func miguFormatRank(formatType string) int {
	switch strings.ToUpper(strings.TrimSpace(formatType)) {
	case "ZQ32":
		return 80
	case "ZQ", "ZQ24":
		return 75
	case "SQ":
		return 70
	case "HQ":
		return 60
	case "I3D", "Z3D":
		return 50
	case "3D60":
		return 40
	case "PQ":
		return 30
	case "LQ":
		return 20
	}
	return 10
}

// ---------- qq ----------

// qqSearchBase is QQ's legacy search CGI.
//
// Only the shc.y.qq.com host still answers: c.y.qq.com (what music-lib and
// this file used to call) now throws a bare 500, and u.y.qq.com's musicu
// search answers code 2001. shc accepts the same w/p/n/t parameters and
// returns the same JSON, including t=8 (albums) and t=9 (singers).
const qqSearchBase = "https://shc.y.qq.com/soso/fcgi-bin/client_search_cp?"

// qqWideSongs uses QQ's classic search CGI.
func qqWideSongs(keyword string, page int) ([]model.Song, error) {
	if page < 1 {
		page = 1
	}
	// The endpoint throws a bare 500 when it is asked for pages too quickly, so
	// one retry keeps a whole platform from vanishing out of a result page.
	var lastErr error
	for attempt := 0; attempt < 2; attempt++ {
		if attempt > 0 {
			time.Sleep(300 * time.Millisecond)
		}
		list, err := qqWideSongsPage(keyword, page)
		if err == nil && len(list) > 0 {
			return list, nil
		}
		if err == nil {
			// An empty page is a real answer, not a failure: stop here.
			return list, nil
		}
		lastErr = err
	}
	if lastErr != nil {
		return nil, lastErr
	}
	return []model.Song{}, nil
}

func qqWideSongsPage(keyword string, page int) ([]model.Song, error) {
	params := url.Values{}
	params.Set("w", keyword)
	params.Set("format", "json")
	params.Set("p", strconv.Itoa(page))
	params.Set("n", strconv.Itoa(SongSearchPageSize))
	params.Set("cr", "1")
	params.Set("new_json", "1")

	body, err := wideGet(qqSearchBase+params.Encode(), map[string]string{
		"Referer": "https://y.qq.com/",
	})
	if err != nil {
		return nil, err
	}

	var resp struct {
		Code int `json:"code"`
		Data struct {
			Song struct {
				List []struct {
					ID       int64  `json:"id"`
					Mid      string `json:"mid"`
					Name     string `json:"name"`
					Title    string `json:"title"`
					Interval int    `json:"interval"`
					Singer   []struct {
						Name string `json:"name"`
					} `json:"singer"`
					Album struct {
						Mid  string `json:"mid"`
						Name string `json:"name"`
					} `json:"album"`
					File struct {
						Size128MP3 int64 `json:"size_128mp3"`
						Size320MP3 int64 `json:"size_320mp3"`
						SizeFlac   int64 `json:"size_flac"`
					} `json:"file"`
					Pay struct {
						PayPlay int `json:"pay_play"`
					} `json:"pay"`
				} `json:"list"`
			} `json:"song"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("qq search json: %w", err)
	}
	if resp.Code != 0 {
		return nil, fmt.Errorf("qq search code %d", resp.Code)
	}

	out := make([]model.Song, 0, len(resp.Data.Song.List))
	for _, it := range resp.Data.Song.List {
		mid := strings.TrimSpace(it.Mid)
		name := firstNonEmpty(it.Name, it.Title)
		if mid == "" || name == "" {
			continue
		}
		artists := make([]string, 0, len(it.Singer))
		for _, a := range it.Singer {
			if v := strings.TrimSpace(a.Name); v != "" {
				artists = append(artists, v)
			}
		}
		size := it.File.Size128MP3
		bitrate := 128
		switch {
		case it.File.SizeFlac > 0:
			size = it.File.SizeFlac
			if it.Interval > 0 {
				bitrate = int(size * 8 / 1000 / int64(it.Interval))
			} else {
				bitrate = 800
			}
		case it.File.Size320MP3 > 0:
			size = it.File.Size320MP3
			bitrate = 320
		}
		albumMID := strings.TrimSpace(it.Album.Mid)
		cover := ""
		if albumMID != "" {
			cover = fmt.Sprintf("https://y.gtimg.cn/music/photo_new/T002R300x300M000%s.jpg", albumMID)
		}
		extra := map[string]string{
			"songmid": mid,
			"song_id": strconv.FormatInt(it.ID, 10),
		}
		if albumMID != "" {
			extra["album_mid"] = albumMID
		}
		out = append(out, model.Song{
			Source:   "qq",
			ID:       mid,
			Name:     name,
			Artist:   strings.Join(artists, "、"),
			Album:    strings.TrimSpace(it.Album.Name),
			AlbumID:  albumMID,
			Duration: it.Interval,
			Size:     size,
			Bitrate:  bitrate,
			Cover:    cover,
			Link:     fmt.Sprintf("https://y.qq.com/n/ryqq/songDetail/%s", mid),
			IsVIP:    it.Pay.PayPlay == 1,
			Extra:    extra,
		})
	}
	return out, nil
}

// ---------- shared helpers ----------

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if strings.TrimSpace(v) != "" {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

func anyInt64(v interface{}) int64 {
	switch t := v.(type) {
	case float64:
		return int64(t)
	case int64:
		return t
	case int:
		return int64(t)
	case string:
		n, _ := strconv.ParseInt(strings.TrimSpace(t), 10, 64)
		return n
	}
	return 0
}

func formatAnyString(v interface{}) string {
	switch t := v.(type) {
	case string:
		return strings.TrimSpace(t)
	case float64:
		return strconv.FormatInt(int64(t), 10)
	case int64:
		return strconv.FormatInt(t, 10)
	case int:
		return strconv.Itoa(t)
	}
	return ""
}

// wideSearchers is the song-search fan-out table. Order only affects merge
// priority: the first platform to contribute a (name, artist) row decides the
// id used for that row. Each fn takes a 1-based page number.
var wideSearchers = []struct {
	name string
	fn   func(string, int) ([]model.Song, error)
}{
	{"netease", neteaseWideSongs},
	{"qq", qqWideSongs},
	{"kugou", kugouWideSongs},
	{"kuwo", kuwoWideSongs},
	{"migu", miguWideSongs},
}

// searchPlatform looks one keyword up on one platform through the same wide
// search that /search uses.
//
// Resolve, lyric, cover and beat lookups used to call music-lib's Search
// wrappers directly. Those are wired to endpoints the platforms no longer
// answer (QQ's musicu search returns 2001 for every keyword) and ask for a
// first page of ten rows, so a fallback could miss the exact version even on a
// platform that has it. Keeping the lookup on wideSearchers means there is one
// search implementation for the whole engine. A name missing from the table
// still falls back to the library's own wrapper.
func searchPlatform(name, keyword string) ([]model.Song, error) {
	for _, s := range wideSearchers {
		if s.name == name {
			return s.fn(keyword, 1)
		}
	}
	if sr := findSource(name); sr != nil {
		return sr.search(keyword)
	}
	return nil, fmt.Errorf("unknown source: %s", name)
}

// ---------- artist search ----------

// Artist is the flat DTO for a singer row, mirroring Playlist.
type Artist struct {
	ID         string `json:"id"`
	Name       string `json:"name"`
	Cover      string `json:"cover"`
	SongCount  int    `json:"songCount"`
	AlbumCount int    `json:"albumCount"`
	Alias      string `json:"alias"`
	Desc       string `json:"desc"`
	Source     string `json:"source"`
	// Platforms lists every (source, id) pair this artist was found under, so
	// the client can fall back to another platform when the primary one has no
	// catalogue for them.
	Platforms []ArtistRef `json:"platforms,omitempty"`
}

// ArtistRef is one platform's handle for an artist.
type ArtistRef struct {
	Source string `json:"source"`
	ID     string `json:"id"`
}

// artistSearchers fans out artist lookups. music-lib has no artist search at
// all, so each platform's own endpoint is used.
var artistSearchers = []struct {
	name string
	fn   func(string) ([]Artist, error)
}{
	{"netease", neteaseArtists},
	{"qq", qqArtists},
	{"kugou", kugouArtists},
	{"kuwo", kuwoArtists},
	{"migu", miguArtists},
}

// SearchArtists queries every platform for artists matching keyword.
func SearchArtists(keyword string, timeout time.Duration) []Artist {
	var wg sync.WaitGroup
	var mu sync.Mutex
	out := make([]Artist, 0, 40)
	for _, s := range artistSearchers {
		wg.Add(1)
		go func(s struct {
			name string
			fn   func(string) ([]Artist, error)
		}) {
			defer wg.Done()
			done := make(chan []Artist, 1)
			go func() {
				list, err := s.fn(keyword)
				if err != nil {
					done <- nil
					return
				}
				done <- list
			}()
			select {
			case list := <-done:
				if len(list) == 0 {
					return
				}
				mu.Lock()
				out = append(out, list...)
				mu.Unlock()
			case <-time.After(timeout):
			}
		}(s)
	}
	wg.Wait()
	// Exact-name matches first, then prefix, then partial matches, then by
	// catalogue size. Searching 张学友 must not surface 谭咏麟 just because he
	// has more tracks; the popularity order only decides between artists with
	// the same match quality (e.g. two different people both called 张学友).
	// sortCollection adds platform/name/id tie-breaks so the order — and with
	// it which platform is kept as the primary row by dedupeArtists — does not
	// depend on which platform's goroutine finished first.
	out = sortCollection(out, func(a Artist) collectionOrder {
		return collectionOrder{
			score: artistRelevance(a, keyword),
			play:  int64(a.SongCount),
			extra: a.AlbumCount,
			src:   sourceRank(a.Source),
			name:  a.Name,
			id:    a.ID,
		}
	})
	return dedupeArtists(out)
}

// dedupeArtists collapses the same singer returned by several platforms into
// one row, keeping the first (most popular) as the primary and remembering
// every platform's id so the client can still fetch songs from the others.
func dedupeArtists(in []Artist) []Artist {
	seen := map[string]int{}
	out := make([]Artist, 0, len(in))
	for _, a := range in {
		key := normalizeKey(a.Name)
		if key == "" {
			continue
		}
		if i, ok := seen[key]; ok {
			// Same artist on another platform: keep one row but prefer the
			// richer metadata, since platforms differ in what they fill in.
			if out[i].Cover == "" && a.Cover != "" {
				out[i].Cover = a.Cover
			}
			if out[i].Desc == "" && a.Desc != "" {
				out[i].Desc = a.Desc
			}
			if out[i].Alias == "" && a.Alias != "" {
				out[i].Alias = a.Alias
			}
			if a.SongCount > out[i].SongCount {
				out[i].SongCount = a.SongCount
			}
			if a.AlbumCount > out[i].AlbumCount {
				out[i].AlbumCount = a.AlbumCount
			}
			out[i].Platforms = appendRef(out[i].Platforms, ArtistRef{a.Source, a.ID})
			continue
		}
		seen[key] = len(out)
		a.Platforms = appendRef(nil, ArtistRef{a.Source, a.ID})
		out = append(out, a)
	}
	return out
}

// appendRef adds a platform handle unless that source is already listed.
func appendRef(refs []ArtistRef, add ArtistRef) []ArtistRef {
	if add.ID == "" {
		return refs
	}
	for _, r := range refs {
		if r.Source == add.Source {
			return refs
		}
	}
	return append(refs, add)
}

func neteaseArtists(keyword string) ([]Artist, error) {
	body, err := wideGet("https://music.163.com/api/search/get?"+url.Values{
		"s": {keyword}, "type": {"100"}, "limit": {"15"}, "offset": {"0"},
	}.Encode(), map[string]string{"Referer": "https://music.163.com/"})
	if err != nil {
		return nil, err
	}
	var resp struct {
		Code   int `json:"code"`
		Result struct {
			Artists []struct {
				ID        int      `json:"id"`
				Name      string   `json:"name"`
				PicURL    string   `json:"picUrl"`
				Alias     []string `json:"alias"`
				AlbumSize int      `json:"albumSize"`
				MusicSize int      `json:"musicSize"`
				BriefDesc string   `json:"briefDesc"`
			} `json:"artists"`
		} `json:"result"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	if resp.Code != 200 {
		return nil, fmt.Errorf("netease artist code %d", resp.Code)
	}
	out := make([]Artist, 0, len(resp.Result.Artists))
	for _, it := range resp.Result.Artists {
		out = append(out, Artist{
			ID: strconv.Itoa(it.ID), Name: strings.TrimSpace(it.Name), Cover: it.PicURL,
			SongCount: it.MusicSize, AlbumCount: it.AlbumSize,
			Alias: strings.Join(it.Alias, " / "), Desc: it.BriefDesc, Source: "netease",
		})
	}
	return out, nil
}

func qqArtists(keyword string) ([]Artist, error) {
	body, err := wideGet(qqSearchBase+url.Values{
		"w": {keyword}, "format": {"json"}, "p": {"1"}, "n": {"15"}, "cr": {"1"},
		"new_json": {"1"}, "t": {"9"},
	}.Encode(), map[string]string{"Referer": "https://y.qq.com/"})
	if err != nil {
		return nil, err
	}
	var resp struct {
		Code int `json:"code"`
		Data struct {
			Singer struct {
				List []struct {
					SingerID   int64  `json:"singerID"`
					SingerMID  string `json:"singerMID"`
					SingerName string `json:"singerName"`
					SingerPic  string `json:"singerPic"`
					SongNum    int    `json:"songNum"`
					AlbumNum   int    `json:"albumNum"`
				} `json:"list"`
			} `json:"singer"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	out := make([]Artist, 0, len(resp.Data.Singer.List))
	for _, it := range resp.Data.Singer.List {
		name := cleanHTMLText(it.SingerName)
		if name == "" {
			continue
		}
		// The mid is what the singer-song lookup needs, so it doubles as the id.
		out = append(out, Artist{
			ID: it.SingerMID, Name: name, Cover: it.SingerPic,
			SongCount: it.SongNum, AlbumCount: it.AlbumNum, Source: "qq",
		})
	}
	return out, nil
}

func kugouArtists(keyword string) ([]Artist, error) {
	body, err := wideGet("http://mobilecdn.kugou.com/api/v3/search/singer?"+url.Values{
		"keyword": {keyword}, "page": {"1"}, "pagesize": {"15"}, "showtype": {"1"},
	}.Encode(), map[string]string{
		"User-Agent": "Mozilla/5.0 (Linux; Android 10; Mobile) Safari/537.36",
	})
	if err != nil {
		return nil, err
	}
	var resp struct {
		Data []struct {
			SingerName string `json:"singername"`
			SingerID   int    `json:"singerid"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	out := make([]Artist, 0, len(resp.Data))
	for _, it := range resp.Data {
		name := strings.TrimSpace(it.SingerName)
		if name == "" || it.SingerID == 0 {
			continue
		}
		out = append(out, Artist{
			ID: strconv.Itoa(it.SingerID), Name: name, Source: "kugou",
		})
	}
	return out, nil
}

func kuwoArtists(keyword string) ([]Artist, error) {
	body, err := wideGet("http://search.kuwo.cn/r.s?"+url.Values{
		"all": {keyword}, "ft": {"artist"}, "itemset": {"web_2013"}, "client": {"kt"},
		"pn": {"0"}, "rn": {"15"}, "rformat": {"json"}, "encoding": {"utf8"},
	}.Encode(), map[string]string{"X-Forwarded-For": utils.RandomChinaIP()})
	if err != nil {
		return nil, err
	}
	// Kuwo answers with single-quoted JSON.
	var resp struct {
		AbsList []struct {
			Artist   string `json:"ARTIST"`
			ArtistID string `json:"ARTISTID"`
			PicPath  string `json:"PICPATH"`
			SongNum  string `json:"SONGNUM"`
			AlbumNum string `json:"ALBUMNUM"`
			Desc     string `json:"desc"`
		} `json:"abslist"`
	}
	if err := json.Unmarshal([]byte(strings.ReplaceAll(string(body), "'", "\"")), &resp); err != nil {
		return nil, err
	}
	out := make([]Artist, 0, len(resp.AbsList))
	for _, it := range resp.AbsList {
		name := cleanHTMLText(it.Artist)
		if name == "" || it.ArtistID == "" {
			continue
		}
		cover := ""
		if it.PicPath != "" {
			cover = "http://img1.kuwo.cn/star/starheads/" + strings.TrimPrefix(it.PicPath, "/")
		}
		songs, _ := strconv.Atoi(it.SongNum)
		albums, _ := strconv.Atoi(it.AlbumNum)
		out = append(out, Artist{
			ID: it.ArtistID, Name: name, Cover: cover,
			SongCount: songs, AlbumCount: albums, Desc: cleanHTMLText(it.Desc), Source: "kuwo",
		})
	}
	return out, nil
}

func miguArtists(keyword string) ([]Artist, error) {
	body, err := wideGet("http://pd.musicapp.migu.cn/MIGUM2.0/v1.0/content/search_all.do?"+url.Values{
		"ua": {"Android_migu"}, "version": {"5.0.1"}, "text": {keyword},
		"pageNo": {"1"}, "pageSize": {"15"},
		"searchSwitch": {`{"song":0,"album":0,"singer":1,"tagSong":0,"mvSong":0,"songlist":0,"bestShow":1}`},
	}.Encode(), map[string]string{
		"User-Agent": "Android_migu/7.41.13 okhttp/3.12.13",
		"Referer":    "https://music.migu.cn/",
	})
	if err != nil {
		return nil, err
	}
	var resp struct {
		SingerResultData struct {
			Result []struct {
				ID   string `json:"id"`
				Name string `json:"name"`
			} `json:"result"`
		} `json:"singerResultData"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	out := make([]Artist, 0, len(resp.SingerResultData.Result))
	for _, it := range resp.SingerResultData.Result {
		name := cleanHTMLText(it.Name)
		if name == "" || it.ID == "" {
			continue
		}
		out = append(out, Artist{ID: it.ID, Name: name, Source: "migu"})
	}
	return out, nil
}

// ---------- artist songs ----------

// ArtistSongs returns the songs of one artist on one platform. Used by the
// 歌手 search mode, where tapping an artist opens their catalogue.
func ArtistSongs(source, id, name string) []Song {
	var list []model.Song
	var err error
	switch source {
	case "netease":
		list, err = neteaseArtistSongs(id)
	case "qq":
		list, err = qqArtistSongs(id)
	case "kugou":
		list, err = kugouArtistSongs(id)
	case "kuwo":
		list, err = kuwoArtistSongs(id, name)
	case "migu":
		list, err = miguArtistSongs(name)
	default:
		return []Song{}
	}
	if err != nil || len(list) == 0 {
		return []Song{}
	}
	out := make([]Song, 0, len(list))
	for _, it := range list {
		out = append(out, Song{
			ID: it.ID, Name: it.Name, Artist: it.Artist, Album: it.Album,
			Duration: it.Duration, Source: source, Cover: it.Cover,
			Bitrate: it.Bitrate, IsVIP: it.IsVIP,
		})
	}
	// Backfill covers the endpoint left blank (kuwo's artist list has none);
	// rows that already carry artwork are skipped.
	return FillCovers(out, 2500*time.Millisecond)
}

func neteaseArtistSongs(id string) ([]model.Song, error) {
	body, err := wideGet("https://music.163.com/api/v1/artist/songs?"+url.Values{
		"id": {id}, "limit": {"50"}, "offset": {"0"}, "order": {"hot"},
	}.Encode(), map[string]string{"Referer": "https://music.163.com/"})
	if err != nil {
		return nil, err
	}
	var resp struct {
		Code  int `json:"code"`
		Songs []struct {
			ID       int    `json:"id"`
			Name     string `json:"name"`
			Duration int    `json:"duration"`
			Fee      int    `json:"fee"`
			Album    struct {
				Name   string `json:"name"`
				PicURL string `json:"picUrl"`
			} `json:"album"`
			Artists []struct {
				Name string `json:"name"`
			} `json:"artists"`
			HMusic struct {
				Size int64 `json:"size"`
			} `json:"hMusic"`
			MMusic struct {
				Size int64 `json:"size"`
			} `json:"mMusic"`
			LMusic struct {
				Size int64 `json:"size"`
			} `json:"lMusic"`
		} `json:"songs"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	out := make([]model.Song, 0, len(resp.Songs))
	for _, it := range resp.Songs {
		artists := make([]string, 0, len(it.Artists))
		for _, a := range it.Artists {
			if v := strings.TrimSpace(a.Name); v != "" {
				artists = append(artists, v)
			}
		}
		duration := it.Duration / 1000
		size := it.LMusic.Size
		if it.HMusic.Size > 0 {
			size = it.HMusic.Size
		} else if it.MMusic.Size > 0 {
			size = it.MMusic.Size
		}
		bitrate := 128
		if duration > 0 && size > 0 {
			bitrate = int(size * 8 / 1000 / int64(duration))
		}
		songID := strconv.Itoa(it.ID)
		out = append(out, model.Song{
			Source:   "netease",
			ID:       songID,
			Name:     strings.TrimSpace(it.Name),
			Artist:   strings.Join(artists, "、"),
			Album:    strings.TrimSpace(it.Album.Name),
			Duration: duration,
			Size:     size,
			Bitrate:  bitrate,
			Cover:    it.Album.PicURL,
			Link:     fmt.Sprintf("https://music.163.com/#/song?id=%d", it.ID),
			IsVIP:    it.Fee == 1,
			Extra:    map[string]string{"song_id": songID},
		})
	}
	return out, nil
}

func qqArtistSongs(singerMid string) ([]model.Song, error) {
	payload, err := json.Marshal(map[string]interface{}{
		"comm": map[string]interface{}{"ct": 24, "cv": 0},
		"req_1": map[string]interface{}{
			"module": "musichall.song_list_server",
			"method": "GetSingerSongList",
			"param": map[string]interface{}{
				"singerMid": singerMid, "begin": 0, "num": 50, "order": 1,
			},
		},
	})
	if err != nil {
		return nil, err
	}
	body, err := wideGet("https://u.y.qq.com/cgi-bin/musicu.fcg?data="+url.QueryEscape(string(payload)), map[string]string{
		"Referer": "https://y.qq.com/",
	})
	if err != nil {
		return nil, err
	}
	var resp struct {
		Req1 struct {
			Code int `json:"code"`
			Data struct {
				SongList []struct {
					SongInfo struct {
						ID       int64  `json:"id"`
						Mid      string `json:"mid"`
						Name     string `json:"name"`
						Title    string `json:"title"`
						Interval int    `json:"interval"`
						Singer   []struct {
							Name string `json:"name"`
						} `json:"singer"`
						Album struct {
							Mid  string `json:"mid"`
							Name string `json:"name"`
						} `json:"album"`
						File struct {
							Size128MP3 int64 `json:"size_128mp3"`
							Size320MP3 int64 `json:"size_320mp3"`
							SizeFlac   int64 `json:"size_flac"`
						} `json:"file"`
						Pay struct {
							PayPlay int `json:"pay_play"`
						} `json:"pay"`
					} `json:"songInfo"`
				} `json:"songList"`
			} `json:"data"`
		} `json:"req_1"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	out := make([]model.Song, 0, len(resp.Req1.Data.SongList))
	for _, row := range resp.Req1.Data.SongList {
		it := row.SongInfo
		name := firstNonEmpty(it.Name, it.Title)
		if it.Mid == "" || name == "" {
			continue
		}
		artists := make([]string, 0, len(it.Singer))
		for _, a := range it.Singer {
			if v := strings.TrimSpace(a.Name); v != "" {
				artists = append(artists, v)
			}
		}
		size := it.File.Size128MP3
		bitrate := 128
		switch {
		case it.File.SizeFlac > 0:
			size = it.File.SizeFlac
			if it.Interval > 0 {
				bitrate = int(size * 8 / 1000 / int64(it.Interval))
			} else {
				bitrate = 800
			}
		case it.File.Size320MP3 > 0:
			size = it.File.Size320MP3
			bitrate = 320
		}
		albumMid := strings.TrimSpace(it.Album.Mid)
		cover := ""
		if albumMid != "" {
			cover = fmt.Sprintf("https://y.gtimg.cn/music/photo_new/T002R300x300M000%s.jpg", albumMid)
		}
		extra := map[string]string{
			"songmid": it.Mid,
			"song_id": strconv.FormatInt(it.ID, 10),
		}
		if albumMid != "" {
			extra["album_mid"] = albumMid
		}
		out = append(out, model.Song{
			Source: "qq", ID: it.Mid, Name: name,
			Artist: strings.Join(artists, "、"), Album: strings.TrimSpace(it.Album.Name),
			AlbumID: albumMid, Duration: it.Interval, Size: size, Bitrate: bitrate,
			Cover: cover, IsVIP: it.Pay.PayPlay == 1, Extra: extra,
		})
	}
	return out, nil
}

func kugouArtistSongs(singerID string) ([]model.Song, error) {
	body, err := wideGet("http://mobilecdn.kugou.com/api/v3/singer/song?"+url.Values{
		"singerid": {singerID}, "page": {"1"}, "pagesize": {"50"}, "sorttype": {"1"},
	}.Encode(), map[string]string{
		"User-Agent": "Mozilla/5.0 (Linux; Android 10; Mobile) Safari/537.36",
	})
	if err != nil {
		return nil, err
	}
	var resp struct {
		Data struct {
			Info []struct {
				Hash       string `json:"hash"`
				SQHash     string `json:"sqhash"`
				Hash320    string `json:"320hash"`
				HashHigh   string `json:"hash_high"`
				Filename   string `json:"filename"`
				AlbumName  string `json:"album_name"`
				AlbumID    string `json:"album_id"`
				Duration   int    `json:"duration"`
				FileSize   int64  `json:"filesize"`
				SQFileSize int64  `json:"sqfilesize"`
				Privilege  int    `json:"privilege"`
				AudioID    int64  `json:"audio_id"`
				AlbumAudio int64  `json:"album_audio_id"`
				TransParam struct {
					Ogg320Hash     string `json:"ogg_320_hash"`
					Ogg128Hash     string `json:"ogg_128_hash"`
					UnionCover     string `json:"union_cover"`
					Ogg320FileSize int64  `json:"ogg_320_filesize"`
					Ogg128FileSize int64  `json:"ogg_128_filesize"`
				} `json:"trans_param"`
			} `json:"info"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	out := make([]model.Song, 0, len(resp.Data.Info))
	for _, it := range resp.Data.Info {
		hash := firstNonEmpty(it.Hash, it.SQHash, it.Hash320, it.TransParam.Ogg320Hash)
		if hash == "" {
			continue
		}
		// filename is "Artist - Song"; the song title is what follows the dash.
		artist, name := splitKugouFilename(it.Filename)
		if name == "" {
			continue
		}
		size := it.FileSize
		if it.SQFileSize > 0 && hash == it.SQHash {
			size = it.SQFileSize
		}
		bitrate := 0
		if it.Duration > 0 && size > 0 {
			bitrate = int(size * 8 / 1000 / int64(it.Duration))
		}
		out = append(out, model.Song{
			Source: "kugou", ID: hash, Name: name, Artist: artist,
			Album: strings.TrimSpace(it.AlbumName), AlbumID: it.AlbumID,
			Duration: it.Duration, Size: size, Bitrate: bitrate,
			Cover: strings.Replace(it.TransParam.UnionCover, "{size}", "240", 1),
			Link:  fmt.Sprintf("https://www.kugou.com/song/#hash=%s", hash),
			Extra: map[string]string{
				"hash":           hash,
				"sq_hash":        it.SQHash,
				"hq_hash":        it.HashHigh,
				"ogg_320_hash":   it.TransParam.Ogg320Hash,
				"ogg_128_hash":   it.TransParam.Ogg128Hash,
				"album_id":       it.AlbumID,
				"audio_id":       strconv.FormatInt(it.AudioID, 10),
				"album_audio_id": strconv.FormatInt(it.AlbumAudio, 10),
				"privilege":      strconv.Itoa(it.Privilege),
			},
		})
	}
	return out, nil
}

// splitKugouFilename splits "Artist - Song" (the singer list endpoint only
// returns the combined filename).
func splitKugouFilename(filename string) (artist, name string) {
	filename = strings.TrimSpace(filename)
	if i := strings.Index(filename, " - "); i > 0 {
		return strings.TrimSpace(filename[:i]), strings.TrimSpace(filename[i+3:])
	}
	return "", filename
}

// Kuwo's backend nodes disagree about the artistid filter: about half the
// requests lose it and answer with either nothing or a single unrelated track
// (a cover of "哪里都是你" for artist 336) whose ARTISTID is 0. Ask again until
// the page holds a track credited to the artist, otherwise 周杰伦 shows up with
// a one-song discography and 林俊杰 with none.
const kuwoArtistAttempts = 5

// kuwoArtistBudget caps how long the retry loop may keep starting attempts.
// Without it five attempts that each hang for wideHTTPTimeout (6 s) add up to
// ~30 s and hit the client's 25 s read timeout first, turning a kuwo stall into
// an error page. An attempt already in flight may finish after the budget, so
// the worst case is kuwoArtistBudget + wideHTTPTimeout (≈21 s).
var kuwoArtistBudget = 15 * time.Second

// kuwoArtistPage is a variable so tests can swap the network call out.
var kuwoArtistPage = kuwoArtistSongsPage

func kuwoArtistSongs(artistID, name string) ([]model.Song, error) {
	var lastErr error
	deadline := time.Now().Add(kuwoArtistBudget)
	for attempt := 0; attempt < kuwoArtistAttempts; attempt++ {
		if attempt > 0 && !time.Now().Before(deadline) {
			break
		}
		list, err := kuwoArtistPage(artistID, name)
		if err != nil {
			lastErr = err
			continue
		}
		lastErr = nil
		if kuwoArtistHasOwnTrack(list, artistID) {
			return list, nil
		}
	}
	if lastErr != nil {
		return nil, lastErr
	}
	// No attempt produced the artist's own tracks: return an empty list rather
	// than other artists' songs. ArtistSongs reports an empty page for kuwo;
	// the caller does not fall through to another platform here.
	return []model.Song{}, nil
}

func kuwoArtistHasOwnTrack(list []model.Song, artistID string) bool {
	for _, it := range list {
		if it.Extra["artist_id"] == artistID {
			return true
		}
	}
	return false
}

func kuwoArtistSongsPage(artistID, name string) ([]model.Song, error) {
	// Kuwo's search endpoint filters by artist id when the keyword is empty.
	body, err := wideGet("http://search.kuwo.cn/r.s?"+url.Values{
		"all": {""}, "ft": {"music"}, "itemset": {"web_2013"}, "client": {"kt"},
		"pn": {"0"}, "rn": {"50"}, "rformat": {"json"}, "encoding": {"utf8"},
		"artistid": {artistID},
	}.Encode(), map[string]string{"X-Forwarded-For": utils.RandomChinaIP()})
	if err != nil {
		return nil, err
	}
	var resp struct {
		AbsList []struct {
			MusicRID string `json:"MUSICRID"`
			SongName string `json:"NAME"`
			Artist   string `json:"ARTIST"`
			ArtistID string `json:"ARTISTID"`
			Album    string `json:"ALBUM"`
			Duration string `json:"DURATION"`
			MInfo    string `json:"MINFO"`
			Pic      string `json:"web_albumpic_short"`
		} `json:"abslist"`
	}
	if err := json.Unmarshal([]byte(strings.ReplaceAll(string(body), "'", "\"")), &resp); err != nil {
		return nil, err
	}
	out := make([]model.Song, 0, len(resp.AbsList))
	for _, it := range resp.AbsList {
		rid := strings.TrimPrefix(strings.TrimSpace(it.MusicRID), "MUSIC_")
		songName := cleanHTMLText(it.SongName)
		if rid == "" || songName == "" {
			continue
		}
		duration, _ := strconv.Atoi(it.Duration)
		cover := ""
		if it.Pic != "" {
			cover = "http://img4.kuwo.cn/star/albumcover/" + strings.TrimPrefix(it.Pic, "/")
		}
		out = append(out, model.Song{
			Source: "kuwo", ID: rid, Name: songName,
			Artist: cleanHTMLText(firstNonEmpty(it.Artist, name)),
			Album:  cleanHTMLText(it.Album), Duration: duration,
			Size: kuwoMInfoSize(it.MInfo), Bitrate: kuwoMInfoBitrate(it.MInfo),
			Cover: cover, Link: fmt.Sprintf("http://www.kuwo.cn/play_detail/%s", rid),
			Extra: map[string]string{"rid": rid, "artist_id": strings.TrimSpace(it.ArtistID)},
		})
	}
	return out, nil
}

// miguArtistSongs falls back to a song search on the artist name: migu's
// singer-song route is not available to unauthenticated clients.
func miguArtistSongs(name string) ([]model.Song, error) {
	if strings.TrimSpace(name) == "" {
		return nil, nil
	}
	return miguWideSongs(name, 1)
}

// ---------- album search ----------

// albumSearchers fans out album lookups. QQ is handled separately below
// because the library's album search rides the same broken musicu endpoint as
// its song search.
var albumSearchers = []struct {
	name string
	fn   func(string) ([]model.Playlist, error)
}{
	{"netease", netease.SearchAlbum},
	{"kugou", kugou.SearchAlbum},
	{"kuwo", kuwo.SearchAlbum},
	{"migu", migu.SearchAlbum},
}

// SearchAlbums searches albums across every platform.
func SearchAlbums(keyword string, timeout time.Duration) []Playlist {
	var wg sync.WaitGroup
	var mu sync.Mutex
	out := make([]Playlist, 0, 60)

	add := func(source string, list []model.Playlist) {
		mu.Lock()
		defer mu.Unlock()
		for _, it := range list {
			name := cleanHTMLText(it.Name)
			if name == "" {
				continue
			}
			out = append(out, playlistDTO(model.Playlist{
				ID: it.ID, Name: name, Cover: it.Cover, TrackCount: it.TrackCount,
				PlayCount: it.PlayCount, Creator: cleanHTMLText(it.Creator),
				Description: it.Description,
			}, source))
		}
	}

	for _, p := range albumSearchers {
		wg.Add(1)
		go func(p struct {
			name string
			fn   func(string) ([]model.Playlist, error)
		}) {
			defer wg.Done()
			type res struct {
				list []model.Playlist
				err  error
			}
			done := make(chan res, 1)
			go func() {
				l, e := p.fn(keyword)
				done <- res{l, e}
			}()
			select {
			case r := <-done:
				if r.err != nil {
					return
				}
				add(p.name, r.list)
			case <-time.After(timeout):
			}
		}(p)
	}

	wg.Add(1)
	go func() {
		defer wg.Done()
		type res struct {
			list []model.Playlist
			err  error
		}
		done := make(chan res, 1)
		go func() {
			l, e := qqWideAlbums(keyword)
			done <- res{l, e}
		}()
		select {
		case r := <-done:
			if r.err != nil {
				return
			}
			add("qq", r.list)
		case <-time.After(timeout):
		}
	}()

	wg.Wait()
	// Rank by how well the album answers the query, then by popularity. Before
	// this the list came back in goroutine-completion order, so the same
	// search showed a different album order every time.
	return sortCollection(out, func(p Playlist) collectionOrder {
		return collectionOrder{
			score: collectionRelevance(p.Name, p.Creator, keyword),
			play:  p.PlayCount,
			extra: p.TrackCount,
			src:   sourceRank(p.Source),
			name:  p.Name,
			id:    p.ID,
		}
	})
}

// qqWideAlbums uses QQ's classic search CGI with t=8 (album). The library's
// musicu-based album search answers 2001 like its song search does.
func qqWideAlbums(keyword string) ([]model.Playlist, error) {
	params := url.Values{}
	params.Set("w", keyword)
	params.Set("format", "json")
	params.Set("p", "1")
	params.Set("n", "20")
	params.Set("t", "8")
	params.Set("cr", "1")
	params.Set("new_json", "1")

	body, err := wideGet(qqSearchBase+params.Encode(), map[string]string{
		"Referer": "https://y.qq.com/",
	})
	if err != nil {
		return nil, err
	}
	var resp struct {
		Code int `json:"code"`
		Data struct {
			Album struct {
				List []struct {
					AlbumID    int64  `json:"albumID"`
					AlbumMID   string `json:"albumMID"`
					AlbumName  string `json:"albumName"`
					AlbumPic   string `json:"albumPic"`
					SingerName string `json:"singerName"`
					SongCount  int    `json:"song_count"`
					PublicTime string `json:"publicTime"`
				} `json:"list"`
			} `json:"album"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("qq album json: %w", err)
	}
	if resp.Code != 0 {
		return nil, fmt.Errorf("qq album code %d", resp.Code)
	}
	out := make([]model.Playlist, 0, len(resp.Data.Album.List))
	for _, it := range resp.Data.Album.List {
		mid := strings.TrimSpace(it.AlbumMID)
		name := cleanHTMLText(it.AlbumName)
		if mid == "" || name == "" {
			continue
		}
		cover := ""
		if mid != "" {
			cover = fmt.Sprintf("https://y.gtimg.cn/music/photo_new/T002R300x300M000%s.jpg", mid)
		}
		out = append(out, model.Playlist{
			ID: mid, Name: name, Cover: cover, TrackCount: it.SongCount,
			Creator: cleanHTMLText(it.SingerName),
			Link:    fmt.Sprintf("https://y.qq.com/n/ryqq/albumDetail/%s", mid),
		})
	}
	return out, nil
}

// ---------- album songs ----------

// AlbumSongs loads the tracks of one album on one platform. The 专辑 search
// mode opens an album with this, mirroring ArtistSongs.
func AlbumSongs(source, id string) []Song {
	if strings.TrimSpace(id) == "" {
		return []Song{}
	}
	var list []model.Song
	var err error
	switch source {
	case "netease":
		list, err = netease.GetAlbumSongs(id)
	case "qq":
		list, err = qq.GetAlbumSongs(id)
	case "kugou":
		list, err = kugou.GetAlbumSongs(id)
	case "kuwo":
		list, err = kuwo.GetAlbumSongs(id)
	case "migu":
		list, err = migu.GetAlbumSongs(id)
	default:
		return []Song{}
	}
	if err != nil || len(list) == 0 {
		return []Song{}
	}
	out := make([]Song, 0, len(list))
	for _, it := range list {
		out = append(out, Song{
			ID: it.ID, Name: it.Name, Artist: it.Artist, Album: it.Album,
			Duration: it.Duration, Source: source, Cover: it.Cover,
			Bitrate: it.Bitrate, IsVIP: it.IsVIP,
		})
	}
	return FillCovers(out, 2500*time.Millisecond)
}
