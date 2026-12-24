package main

import (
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
	"os/exec"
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
	bin      string
	socket   string
	logPath  string
	width    int
	height   int
	fps      int
	bitrate  int
	stopUVC  bool
	httpAddr string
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

type activeTap struct {
	mu   sync.Mutex
	conn net.Conn
	cmd  *exec.Cmd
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

func envBool(name string, def bool) bool {
	v := strings.ToLower(strings.TrimSpace(os.Getenv(name)))
	if v == "" {
		return def
	}
	return v == "1" || v == "true" || v == "yes" || v == "on"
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

func (c *runtimeConfig) update(width, height, fps, bitrate int) (bool, error) {
	if !isAllowedResolution(width, height) {
		return false, fmt.Errorf("unsupported resolution %dx%d (16:9 presets only)", width, height)
	}
	c.mu.RLock()
	cur := tapSettings{Width: c.width, Height: c.height, FPS: c.fps, Bitrate: c.bitrate}
	c.mu.RUnlock()
	if fps == 0 {
		fps = cur.FPS
	}
	if fps < 10 || fps > 60 {
		return false, fmt.Errorf("fps must be 10..60")
	}
	if bitrate == 0 {
		bitrate = defaultBitrate(width, height)
	}
	if bitrate < 200 || bitrate > 20000 {
		return false, fmt.Errorf("bitrate must be 200..20000 kbps")
	}
	next := tapSettings{Width: width, Height: height, FPS: fps, Bitrate: bitrate}
	if next == cur {
		return false, nil
	}
	c.mu.Lock()
	c.width, c.height, c.fps, c.bitrate = width, height, fps, bitrate
	c.mu.Unlock()
	return true, nil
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
		bin:      getenvDefault("RK_WEBCAM_TAP_BIN", "/oem/usr/bin/rk_mpi_uvc"),
		socket:   getenvDefault("RK_WEBCAM_SOCKET", "/tmp/rk_cam_h264.sock"),
		logPath:  getenvDefault("RK_WEBCAM_TAP_LOG", "/tmp/rk_webrtc_tap.log"),
		width:    envInt("RK_WEBCAM_WIDTH", 1280, 320, 1920),
		height:   envInt("RK_WEBCAM_HEIGHT", 720, 240, 1080),
		fps:      envInt("RK_WEBCAM_FPS", 30, 10, 60),
		bitrate:  envInt("RK_WEBCAM_BITRATE", 0, 0, 20000),
		stopUVC:  envBool("RK_WEBCAM_STOP_UVC", false),
		httpAddr: getenvDefault("RK_WEBCAM_HTTP", ":8080"),
	}
	flag.StringVar(&cfg.bin, "tap-bin", cfg.bin, "rk_mpi_uvc binary path")
	flag.StringVar(&cfg.socket, "socket", cfg.socket, "Unix socket for H264 tap")
	flag.StringVar(&cfg.logPath, "tap-log", cfg.logPath, "tap child log file")
	flag.IntVar(&cfg.width, "width", cfg.width, "camera width")
	flag.IntVar(&cfg.height, "height", cfg.height, "camera height")
	flag.IntVar(&cfg.fps, "fps", cfg.fps, "camera fps")
	flag.IntVar(&cfg.bitrate, "bitrate", cfg.bitrate, "H264 bitrate in kbps (0=auto)")
	flag.BoolVar(&cfg.stopUVC, "stop-uvc", cfg.stopUVC, "stop /etc/init.d/S99uvc before starting tap")
	flag.StringVar(&cfg.httpAddr, "http", cfg.httpAddr, "HTTP listen address")
	flag.Parse()

	if cfg.bitrate == 0 {
		cfg.bitrate = defaultBitrate(cfg.width, cfg.height)
	}

	if cfg.stopUVC {
		log.Printf("stopping S99uvc to free camera")
		cmd := exec.Command("/etc/init.d/S99uvc", "stop")
		cmd.Stdout = os.Stdout
		cmd.Stderr = os.Stderr
		if err := cmd.Run(); err != nil {
			log.Printf("stop S99uvc failed: %v", err)
		}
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

	_ = os.Remove(cfg.logPath)
	tapLog, err := os.OpenFile(cfg.logPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0644)
	if err != nil {
		log.Fatalf("open tap log: %v", err)
	}
	defer tapLog.Close()

	stop := make(chan struct{})
	tapDone := make(chan struct{})
	var active activeTap
	go runTapSupervisor(cfg, rc, track, tapLog, stop, &active, tapDone)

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
		handleConfig(w, r, rc, &active)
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
		log.Printf("HTTP/WebRTC server listening on %s", cfg.httpAddr)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatalf("http server: %v", err)
		}
	}()

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	<-sigCh
	log.Printf("shutting down")
	close(stop)
	active.stop()
	_ = srv.Close()
	select {
	case <-tapDone:
	case <-time.After(5 * time.Second):
		log.Printf("timed out waiting for tap process")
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

func handleConfig(w http.ResponseWriter, r *http.Request, rc *runtimeConfig, active *activeTap) {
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
		changed, err := rc.update(req.Width, req.Height, req.FPS, req.Bitrate)
		if err != nil {
			writeJSONError(w, http.StatusBadRequest, err.Error())
			return
		}
		cur := rc.snapshot()
		if changed {
			log.Printf("config changed: %dx%d@%d bitrate=%d kbps; restarting tap",
				cur.Width, cur.Height, cur.FPS, cur.Bitrate)
			active.stop()
		}
		writeJSON(w, http.StatusOK, cur)
	default:
		writeJSONError(w, http.StatusMethodNotAllowed, "method not allowed")
	}
}

func (a *activeTap) set(conn net.Conn, cmd *exec.Cmd) {
	a.mu.Lock()
	a.conn = conn
	a.cmd = cmd
	a.mu.Unlock()
}

func (a *activeTap) stop() {
	a.mu.Lock()
	conn, cmd := a.conn, a.cmd
	a.mu.Unlock()
	if conn != nil {
		_ = conn.Close()
	}
	if cmd != nil && cmd.Process != nil {
		_ = cmd.Process.Signal(syscall.SIGTERM)
	}
}

func runTapSupervisor(cfg tapConfig, rc *runtimeConfig,
	track *webrtc.TrackLocalStaticSample, tapLog *os.File,
	stop <-chan struct{}, active *activeTap, done chan<- struct{}) {
	defer close(done)
	for {
		s := rc.snapshot()
		conn, cmd, err := startTap(cfg, s, tapLog)
		if err != nil {
			log.Printf("tap start failed: %v", err)
		} else {
			active.set(conn, cmd)
			readTapFrames(conn, track, s.FPS)
			_ = conn.Close()
			_ = cmd.Process.Signal(syscall.SIGTERM)
			waitCh := make(chan error, 1)
			go func() { waitCh <- cmd.Wait() }()
			select {
			case err := <-waitCh:
				if err != nil {
					log.Printf("tap process exited: %v", err)
				}
			case <-time.After(3 * time.Second):
				_ = cmd.Process.Kill()
				<-waitCh
				log.Printf("tap process killed after timeout")
			}
			active.set(nil, nil)
		}
		select {
		case <-stop:
			return
		case <-time.After(time.Second):
		}
	}
}

func startTap(cfg tapConfig, s tapSettings, tapLog *os.File) (net.Conn, *exec.Cmd, error) {
	_ = os.Remove(cfg.socket)
	cmd := exec.Command(cfg.bin, "--tap", "--tap-socket", cfg.socket)
	env := os.Environ()
	env = append(env,
		"HOME=/oem",
		"LD_LIBRARY_PATH=/oem/usr/lib:/oem/lib:/usr/lib:/lib",
		"PATH=/oem/usr/bin:/usr/sbin:/usr/bin:/sbin:/bin",
		"rk_mpi_uvc_log_level=2",
		"RK_WEBCAM_SOCKET="+cfg.socket,
		fmt.Sprintf("RK_WEBCAM_WIDTH=%d", s.Width),
		fmt.Sprintf("RK_WEBCAM_HEIGHT=%d", s.Height),
		fmt.Sprintf("RK_WEBCAM_FPS=%d", s.FPS),
		fmt.Sprintf("RK_WEBCAM_BITRATE=%d", s.Bitrate),
	)
	cmd.Env = env
	cmd.Stdout = tapLog
	cmd.Stderr = tapLog
	if err := cmd.Start(); err != nil {
		return nil, nil, fmt.Errorf("start tap %s: %w", cfg.bin, err)
	}
	log.Printf("tap process started pid=%d %dx%d@%d bitrate=%d kbps socket=%s",
		cmd.Process.Pid, s.Width, s.Height, s.FPS, s.Bitrate, cfg.socket)

	var conn net.Conn
	var dialErr error
	for i := 0; i < 80; i++ {
		conn, dialErr = net.DialTimeout("unix", cfg.socket, 200*time.Millisecond)
		if dialErr == nil {
			return conn, cmd, nil
		}
		time.Sleep(100 * time.Millisecond)
	}
	_ = cmd.Process.Signal(syscall.SIGTERM)
	waitCh := make(chan error, 1)
	go func() { waitCh <- cmd.Wait() }()
	select {
	case <-waitCh:
	case <-time.After(2 * time.Second):
		_ = cmd.Process.Kill()
		<-waitCh
	}
	return nil, nil, fmt.Errorf("connect tap socket %s: %v (see %s)",
		cfg.socket, dialErr, cfg.logPath)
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

func readTapFrames(conn net.Conn, track *webrtc.TrackLocalStaticSample, fps int) {
	duration := time.Second / time.Duration(fps)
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
