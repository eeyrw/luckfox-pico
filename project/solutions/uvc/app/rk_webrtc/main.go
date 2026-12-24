package main

import (
	"bufio"
	"bytes"
	_ "embed"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"
)

//go:embed index.html
var indexHTML []byte

type tapConfig struct {
	socket    string
	ctlSocket string
	httpAddr  string
	width     int
	height    int
	fps       int
	bitrate   int
}

type tapSettings struct {
	Width   int `json:"width"`
	Height  int `json:"height"`
	FPS     int `json:"fps"`
	Bitrate int `json:"bitrate"`
}

type resolution struct {
	Width  int `json:"width"`
	Height int `json:"height"`
}

var allowedResolutions = []resolution{
	{Width: 640, Height: 360},
	{Width: 960, Height: 540},
	{Width: 1280, Height: 720},
	{Width: 1920, Height: 1080},
}

type runtimeConfig struct {
	mu      sync.RWMutex
	width   int
	height  int
	fps     int
	bitrate int
}

type h264Cache struct {
	mu       sync.Mutex
	sps      []byte
	pps      []byte
	frameCnt uint64
}

type activeConn struct {
	mu   sync.Mutex
	conn net.Conn
}

var globalCache = &h264Cache{}

func envInt(name string, def, min, max int) int {
	v := os.Getenv(name)
	if v == "" {
		return def
	}
	n, err := strconv.Atoi(v)
	if err != nil || n < min || n > max {
		return def
	}
	return n
}

func defaultBitrate(width, height int) int {
	switch {
	case width >= 1920 && height >= 1080:
		return 6000
	case width >= 1280 && height >= 720:
		return 4000
	case width >= 960 && height >= 540:
		return 2000
	default:
		return 1000
	}
}

func isAllowedResolution(width, height int) bool {
	for _, r := range allowedResolutions {
		if r.Width == width && r.Height == height {
			return true
		}
	}
	return false
}

func (c *runtimeConfig) snapshot() tapSettings {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return tapSettings{Width: c.width, Height: c.height, FPS: c.fps, Bitrate: c.bitrate}
}

func (c *runtimeConfig) candidate(width, height, fps, bitrate int) (tapSettings, bool, error) {
	if !isAllowedResolution(width, height) {
		return tapSettings{}, false, fmt.Errorf("unsupported resolution %dx%d (16:9 presets only)", width, height)
	}
	cur := c.snapshot()
	if fps == 0 {
		fps = cur.FPS
	}
	if fps < 10 || fps > 60 {
		return tapSettings{}, false, fmt.Errorf("fps must be 10..60")
	}
	if bitrate == 0 {
		bitrate = defaultBitrate(width, height)
	}
	if bitrate < 200 || bitrate > 20000 {
		return tapSettings{}, false, fmt.Errorf("bitrate must be 200..20000 kbps")
	}
	next := tapSettings{Width: width, Height: height, FPS: fps, Bitrate: bitrate}
	return next, next != cur, nil
}

func (c *runtimeConfig) set(s tapSettings) {
	c.mu.Lock()
	c.width, c.height, c.fps, c.bitrate = s.Width, s.Height, s.FPS, s.Bitrate
	c.mu.Unlock()
}

func h264Codec() webrtc.RTPCodecCapability {
	return webrtc.RTPCodecCapability{
		MimeType:    webrtc.MimeTypeH264,
		ClockRate:   90000,
		SDPFmtpLine: "level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f",
	}
}

func newTrack() (*webrtc.TrackLocalStaticSample, error) {
	return webrtc.NewTrackLocalStaticSample(h264Codec(), "video", "luckfox-camera")
}

func newAPI() *webrtc.API {
	me := &webrtc.MediaEngine{}
	// Offer/answer only needs H264 receive. Registering H264 alone makes the
	// answer choose the camera's hardware H264 stream instead of VP8/VP9.
	for _, pt := range []webrtc.PayloadType{102, 106, 108, 127} {
		_ = me.RegisterCodec(webrtc.RTPCodecParameters{
			RTPCodecCapability: h264Codec(),
			PayloadType:        pt,
		}, webrtc.RTPCodecTypeVideo)
	}
	return webrtc.NewAPI(webrtc.WithMediaEngine(me))
}

func main() {
	cfg := tapConfig{
		socket:    getenvDefault("RK_WEBCAM_SOCKET", "/tmp/rk_cam_h264.sock"),
		ctlSocket: getenvDefault("RK_WEBCAM_CTL_SOCKET", "/tmp/rk_cam_h264_ctl.sock"),
		httpAddr:  getenvDefault("RK_WEBCAM_HTTP", ":8080"),
		width:     envInt("RK_WEBCAM_WIDTH", 1280, 320, 1920),
		height:    envInt("RK_WEBCAM_HEIGHT", 720, 240, 1080),
		fps:       envInt("RK_WEBCAM_FPS", 30, 10, 60),
		bitrate:   envInt("RK_WEBCAM_BITRATE", 0, 0, 20000),
	}
	flag.StringVar(&cfg.socket, "socket", cfg.socket, "share data Unix socket")
	flag.StringVar(&cfg.ctlSocket, "ctl-socket", cfg.ctlSocket, "share control Unix socket")
	flag.StringVar(&cfg.httpAddr, "http", cfg.httpAddr, "HTTP listen address")
	flag.IntVar(&cfg.width, "width", cfg.width, "camera width")
	flag.IntVar(&cfg.height, "height", cfg.height, "camera height")
	flag.IntVar(&cfg.fps, "fps", cfg.fps, "camera fps")
	flag.IntVar(&cfg.bitrate, "bitrate", cfg.bitrate, "H264 bitrate in kbps (0=auto)")
	flag.Parse()

	if cfg.bitrate == 0 {
		cfg.bitrate = defaultBitrate(cfg.width, cfg.height)
	}

	rc := &runtimeConfig{
		width:   cfg.width,
		height:  cfg.height,
		fps:     cfg.fps,
		bitrate: cfg.bitrate,
	}

	track, err := newTrack()
	if err != nil {
		log.Fatalf("create track: %v", err)
	}
	api := newAPI()

	stop := make(chan struct{})
	tapDone := make(chan struct{})
	var active activeConn
	go runTapClient(cfg, rc, track, stop, &active, tapDone)

	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(indexHTML)
	})
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		globalCache.mu.Lock()
		frames := globalCache.frameCnt
		globalCache.mu.Unlock()
		cur := rc.snapshot()
		_, _ = fmt.Fprintf(w, "ok frames=%d config=%dx%d@%d bitrate=%d\n",
			frames, cur.Width, cur.Height, cur.FPS, cur.Bitrate)
	})
	mux.HandleFunc("/config", func(w http.ResponseWriter, r *http.Request) {
		handleConfig(w, r, cfg, rc)
	})
	mux.HandleFunc("/offer", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		handleOffer(w, r, api, track, rc)
	})

	srv := &http.Server{Addr: cfg.httpAddr, Handler: mux}
	go func() {
		log.Printf("HTTP/WebRTC server listening on %s (attach %s)", cfg.httpAddr, cfg.socket)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatalf("http server: %v", err)
		}
	}()

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	<-sigCh
	log.Printf("shutting down")
	close(stop)
	active.close()
	_ = srv.Close()
	select {
	case <-tapDone:
	case <-time.After(3 * time.Second):
		log.Printf("timed out waiting for tap client")
	}
}

func (a *activeConn) set(conn net.Conn) {
	a.mu.Lock()
	a.conn = conn
	a.mu.Unlock()
}

func (a *activeConn) close() {
	a.mu.Lock()
	conn := a.conn
	a.conn = nil
	a.mu.Unlock()
	if conn != nil {
		_ = conn.Close()
	}
}

func pushShareConfig(ctlSocket string, s tapSettings) error {
	conn, err := net.DialTimeout("unix", ctlSocket, 500*time.Millisecond)
	if err != nil {
		return err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(1500 * time.Millisecond))
	cmd := fmt.Sprintf("SET %d %d %d %d\n", s.Width, s.Height, s.FPS, s.Bitrate)
	if _, err := io.WriteString(conn, cmd); err != nil {
		return err
	}
	line, err := bufio.NewReader(conn).ReadString('\n')
	if err != nil {
		return err
	}
	line = strings.TrimSpace(line)
	if !strings.HasPrefix(line, "OK ") {
		return fmt.Errorf("share control: %s", line)
	}
	return nil
}

func waitOrStop(stop <-chan struct{}, d time.Duration) bool {
	select {
	case <-stop:
		return false
	case <-time.After(d):
		return true
	}
}

func runTapClient(cfg tapConfig, rc *runtimeConfig,
	track *webrtc.TrackLocalStaticSample, stop <-chan struct{},
	active *activeConn, done chan<- struct{}) {
	defer close(done)
	var lastErrLog time.Time
	logRetry := func(format string, args ...any) {
		if time.Since(lastErrLog) >= 5*time.Second {
			log.Printf(format, args...)
			lastErrLog = time.Now()
		}
	}
	for {
		select {
		case <-stop:
			return
		default:
		}
		s := rc.snapshot()
		if err := pushShareConfig(cfg.ctlSocket, s); err != nil {
			logRetry("share control not ready (%s): %v", cfg.ctlSocket, err)
			if !waitOrStop(stop, 200*time.Millisecond) {
				return
			}
			continue
		}
		conn, err := net.DialTimeout("unix", cfg.socket, 300*time.Millisecond)
		if err != nil {
			logRetry("share data connect failed (%s): %v", cfg.socket, err)
			if !waitOrStop(stop, 300*time.Millisecond) {
				return
			}
			continue
		}
		active.set(conn)
		log.Printf("share data connected %s", cfg.socket)
		readTapFrames(conn, track, rc)
		active.set(nil)
		_ = conn.Close()
		if !waitOrStop(stop, 300*time.Millisecond) {
			return
		}
	}
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeJSONError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}

func handleConfig(w http.ResponseWriter, r *http.Request, cfg tapConfig,
	rc *runtimeConfig) {
	switch r.Method {
	case http.MethodGet:
		writeJSON(w, http.StatusOK, rc.snapshot())
	case http.MethodPost:
		var req struct {
			Width   int `json:"width"`
			Height  int `json:"height"`
			FPS     int `json:"fps"`
			Bitrate int `json:"bitrate"`
		}
		if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
			writeJSONError(w, http.StatusBadRequest, "bad json")
			return
		}
		next, changed, err := rc.candidate(req.Width, req.Height, req.FPS, req.Bitrate)
		if err != nil {
			writeJSONError(w, http.StatusBadRequest, err.Error())
			return
		}
		if changed {
			if err := pushShareConfig(cfg.ctlSocket, next); err != nil {
				writeJSONError(w, http.StatusBadGateway, "share control unavailable: "+err.Error())
				return
			}
			rc.set(next)
			log.Printf("config changed: %dx%d@%d bitrate=%d kbps",
				next.Width, next.Height, next.FPS, next.Bitrate)
		}
		writeJSON(w, http.StatusOK, rc.snapshot())
	default:
		writeJSONError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func getenvDefault(name, def string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return def
}

type sdpMessage struct {
	Type string `json:"type"`
	SDP  string `json:"sdp"`
}

func handleOffer(w http.ResponseWriter, r *http.Request, api *webrtc.API,
	track *webrtc.TrackLocalStaticSample, rc *runtimeConfig) {
	var offer sdpMessage
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&offer); err != nil {
		http.Error(w, "bad json", http.StatusBadRequest)
		return
	}
	if offer.Type != "offer" || offer.SDP == "" {
		http.Error(w, "not an offer", http.StatusBadRequest)
		return
	}
	pc, err := api.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	pc.OnConnectionStateChange(func(st webrtc.PeerConnectionState) {
		log.Printf("peer state: %s", st)
		if st == webrtc.PeerConnectionStateFailed || st == webrtc.PeerConnectionStateClosed {
			go func() { _ = pc.Close() }()
		}
	})
	pc.OnICEConnectionStateChange(func(st webrtc.ICEConnectionState) {
		log.Printf("ice state: %s", st)
	})
	if _, err := pc.AddTrack(track); err != nil {
		_ = pc.Close()
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	if err := pc.SetRemoteDescription(webrtc.SessionDescription{
		Type: webrtc.SDPTypeOffer,
		SDP:  offer.SDP,
	}); err != nil {
		_ = pc.Close()
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	answer, err := pc.CreateAnswer(nil)
	if err != nil {
		_ = pc.Close()
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	gatherDone := webrtc.GatheringCompletePromise(pc)
	if err := pc.SetLocalDescription(answer); err != nil {
		_ = pc.Close()
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	select {
	case <-gatherDone:
	case <-time.After(3 * time.Second):
	}
	local := pc.LocalDescription()
	if local == nil {
		_ = pc.Close()
		http.Error(w, "no local description", http.StatusInternalServerError)
		return
	}
	resp := sdpMessage{Type: "answer", SDP: local.SDP}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(resp)
	cur := rc.snapshot()
	log.Printf("offer answered (%dx%d@%d bitrate=%d)", cur.Width, cur.Height, cur.FPS, cur.Bitrate)
}

func readTapFrames(conn net.Conn, track *webrtc.TrackLocalStaticSample,
	rc *runtimeConfig) {
	var duration time.Duration
	lastFPS := 0
	for {
		var hdr [4]byte
		if _, err := io.ReadFull(conn, hdr[:]); err != nil {
			log.Printf("tap socket closed: %v", err)
			return
		}
		n := binary.BigEndian.Uint32(hdr[:])
		if n == 0 || n > 16*1024*1024 {
			log.Printf("invalid tap frame length %d", n)
			return
		}
		fps := rc.snapshot().FPS
		if fps != lastFPS {
			if fps <= 0 {
				fps = 30
			}
			duration = time.Second / time.Duration(fps)
			lastFPS = fps
		}
		buf := make([]byte, n)
		if _, err := io.ReadFull(conn, buf); err != nil {
			log.Printf("tap read frame failed: %v", err)
			return
		}
		frame := normalizeH264(buf)
		if len(frame) == 0 {
			continue
		}
		globalCache.mu.Lock()
		globalCache.frameCnt++
		cnt := globalCache.frameCnt
		globalCache.mu.Unlock()
		if cnt <= 3 || cnt%150 == 0 {
			log.Printf("h264 frame %d len=%d", cnt, len(frame))
		}
		if err := track.WriteSample(media.Sample{Data: frame, Duration: duration}); err != nil {
			if !errors.Is(err, io.ErrClosedPipe) {
				log.Printf("WriteSample: %v", err)
			}
		}
	}
}

// splitAnnexB returns NAL payloads (without start codes).
func splitAnnexB(data []byte) [][]byte {
	var out [][]byte
	nextStart := func(from int) (int, int) {
		for i := from; i+3 <= len(data); i++ {
			if i+4 <= len(data) && data[i] == 0 && data[i+1] == 0 && data[i+2] == 0 && data[i+3] == 1 {
				return i, 4
			}
			if data[i] == 0 && data[i+1] == 0 && data[i+2] == 1 {
				return i, 3
			}
		}
		return -1, 0
	}
	pos := 0
	for {
		sc, scLen := nextStart(pos)
		if sc < 0 {
			break
		}
		start := sc + scLen
		next, _ := nextStart(start)
		end := next
		if end < 0 {
			end = len(data)
		}
		if end > start {
			out = append(out, data[start:end])
		}
		if next < 0 {
			break
		}
		pos = next
	}
	return out
}

func normalizeH264(data []byte) []byte {
	nals := splitAnnexB(data)
	if len(nals) == 0 {
		if len(data) > 0 {
			nals = [][]byte{data}
		} else {
			return nil
		}
	}

	var sps, pps []byte
	hasSPS, hasPPS, hasIDR := false, false, false
	for _, nal := range nals {
		if len(nal) == 0 {
			continue
		}
		switch nal[0] & 0x1f {
		case 7:
			sps = append([]byte(nil), nal...)
			hasSPS = true
		case 8:
			pps = append([]byte(nil), nal...)
			hasPPS = true
		case 5:
			hasIDR = true
		}
	}

	globalCache.mu.Lock()
	if len(sps) > 0 {
		globalCache.sps = sps
	}
	if len(pps) > 0 {
		globalCache.pps = pps
	}
	cachedSPS := append([]byte(nil), globalCache.sps...)
	cachedPPS := append([]byte(nil), globalCache.pps...)
	globalCache.mu.Unlock()

	var out bytes.Buffer
	writeNAL := func(nal []byte) {
		if len(nal) == 0 {
			return
		}
		out.Write([]byte{0, 0, 0, 1})
		out.Write(nal)
	}
	if hasIDR && !hasSPS && len(cachedSPS) > 0 {
		writeNAL(cachedSPS)
	}
	if hasIDR && !hasPPS && len(cachedPPS) > 0 {
		writeNAL(cachedPPS)
	}
	for _, nal := range nals {
		writeNAL(nal)
	}
	return out.Bytes()
}
