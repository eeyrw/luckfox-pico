// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * rk_lcd_preview - send a low-resolution camera frame to the 192x64
 * ST7565 dual monochrome framebuffer.
 *
 * Frames come from the RV1106 ISP low-resolution path (rkisp_mainpath_4x4sampling,
 * /dev/video14, 320x180 NV12) so the normal UVC/WebRTC pipelines on the main
 * and self paths keep running. The image is cropped to 3:1, downsampled with a
 * small box filter, inverted for the ST7565 "1 = dark dot" panel polarity, and
 * written as XRGB8888 to /dev/fb0. The DRM driver performs the final 8x8 Bayer
 * ordered dithering to 1bpp in st7565_fb_dirty().
 */

#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <linux/videodev2.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <math.h>
#include <unistd.h>

#define LCD_W 192
#define LCD_H 64
#define NUM_BUFS 3
#define DEFAULT_VIDEO_DEV "/dev/video14"
#define DEFAULT_FB_DEV "/dev/fb0"

struct capture_buf {
	void *start;
	size_t length;
};

struct capture {
	int fd;
	unsigned int width;
	unsigned int height;
	unsigned int bytesperline;
	unsigned int sizeimage;
	unsigned int num_planes;
	struct capture_buf bufs[NUM_BUFS];
	unsigned int nbufs;
};

static volatile sig_atomic_t g_running = 1;
static int g_quiet;
static int g_gain_pct = 170;	/* brighten mid-tones on reflective LCD */
static int g_offset = 12;

static void on_signal(int sig)
{
	(void)sig;
	g_running = 0;
}

static void log_msg(const char *fmt, ...)
{
	va_list ap;

	if (g_quiet)
		return;
	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
}

static int xioctl(int fd, unsigned long req, void *arg)
{
	int ret;

	do {
		ret = ioctl(fd, req, arg);
	} while (ret < 0 && errno == EINTR);
	return ret;
}

static int write_all(int fd, const void *buf, size_t len)
{
	const uint8_t *p = buf;

	while (len > 0) {
		ssize_t n = write(fd, p, len);

		if (n > 0) {
			p += n;
			len -= (size_t)n;
			continue;
		}
		if (n < 0 && errno == EINTR)
			continue;
		return -1;
	}
	return 0;
}

static int capture_queue(struct capture *cap, unsigned int idx)
{
	struct v4l2_buffer buf;
	struct v4l2_plane planes[VIDEO_MAX_PLANES];

	memset(&buf, 0, sizeof(buf));
	memset(planes, 0, sizeof(planes));
	planes[0].length = (uint32_t)cap->bufs[idx].length;
	buf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	buf.memory = V4L2_MEMORY_MMAP;
	buf.index = idx;
	buf.m.planes = planes;
	buf.length = 1;

	if (xioctl(cap->fd, VIDIOC_QBUF, &buf) < 0) {
		log_msg("rk_lcd_preview: VIDIOC_QBUF %u failed: %s\n", idx,
			strerror(errno));
		return -1;
	}
	return 0;
}

static void capture_close(struct capture *cap)
{
	unsigned int i;

	if (cap->fd >= 0) {
		enum v4l2_buf_type type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;

		(void)xioctl(cap->fd, VIDIOC_STREAMOFF, &type);
	}
	for (i = 0; i < cap->nbufs; i++) {
		if (cap->bufs[i].start && cap->bufs[i].start != MAP_FAILED)
			munmap(cap->bufs[i].start, cap->bufs[i].length);
	}
	if (cap->fd >= 0)
		close(cap->fd);
	memset(cap, 0, sizeof(*cap));
	cap->fd = -1;
}

static int capture_open(struct capture *cap, const char *dev)
{
	struct v4l2_format fmt;
	struct v4l2_requestbuffers req;
	enum v4l2_buf_type type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	unsigned int i;

	memset(cap, 0, sizeof(*cap));
	cap->fd = -1;

	cap->fd = open(dev, O_RDWR | O_NONBLOCK | O_CLOEXEC);
	if (cap->fd < 0) {
		log_msg("rk_lcd_preview: open %s failed: %s\n", dev,
			strerror(errno));
		return -1;
	}

	memset(&fmt, 0, sizeof(fmt));
	fmt.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	fmt.fmt.pix_mp.width = 320;
	fmt.fmt.pix_mp.height = 180;
	fmt.fmt.pix_mp.pixelformat = V4L2_PIX_FMT_NV12;
	fmt.fmt.pix_mp.field = V4L2_FIELD_NONE;
	fmt.fmt.pix_mp.num_planes = 1;
	if (xioctl(cap->fd, VIDIOC_S_FMT, &fmt) < 0) {
		log_msg("rk_lcd_preview: VIDIOC_S_FMT failed: %s\n",
			strerror(errno));
		goto fail;
	}
	cap->width = fmt.fmt.pix_mp.width;
	cap->height = fmt.fmt.pix_mp.height;
	cap->bytesperline = fmt.fmt.pix_mp.plane_fmt[0].bytesperline;
	cap->sizeimage = fmt.fmt.pix_mp.plane_fmt[0].sizeimage;
	cap->num_planes = fmt.fmt.pix_mp.num_planes;
	if (cap->bytesperline < cap->width)
		cap->bytesperline = cap->width;
	if (cap->width < LCD_W || cap->height < LCD_H || cap->num_planes != 1) {
		log_msg("rk_lcd_preview: unusable fmt %ux%u planes=%u\n",
			cap->width, cap->height, cap->num_planes);
		goto fail;
	}

	memset(&req, 0, sizeof(req));
	req.count = NUM_BUFS;
	req.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	req.memory = V4L2_MEMORY_MMAP;
	if (xioctl(cap->fd, VIDIOC_REQBUFS, &req) < 0 || req.count < 1) {
		log_msg("rk_lcd_preview: VIDIOC_REQBUFS failed: %s\n",
			strerror(errno));
		goto fail;
	}
	if (req.count > NUM_BUFS)
		req.count = NUM_BUFS;

	for (i = 0; i < req.count; i++) {
		struct v4l2_buffer buf;
		struct v4l2_plane planes[VIDEO_MAX_PLANES];

		memset(&buf, 0, sizeof(buf));
		memset(planes, 0, sizeof(planes));
		buf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
		buf.memory = V4L2_MEMORY_MMAP;
		buf.index = i;
		buf.m.planes = planes;
		buf.length = VIDEO_MAX_PLANES;
		if (xioctl(cap->fd, VIDIOC_QUERYBUF, &buf) < 0) {
			log_msg("rk_lcd_preview: VIDIOC_QUERYBUF %u failed: %s\n",
				i, strerror(errno));
			goto fail;
		}
		if (buf.length < 1) {
			log_msg("rk_lcd_preview: buffer %u has no planes\n", i);
			goto fail;
		}
		cap->bufs[i].length = planes[0].length;
		cap->bufs[i].start =
			mmap(NULL, planes[0].length, PROT_READ | PROT_WRITE,
			     MAP_SHARED, cap->fd, planes[0].m.mem_offset);
		if (cap->bufs[i].start == MAP_FAILED) {
			cap->bufs[i].start = NULL;
			log_msg("rk_lcd_preview: mmap %u failed: %s\n", i,
				strerror(errno));
			goto fail;
		}
		cap->nbufs = i + 1;
	}

	for (i = 0; i < cap->nbufs; i++) {
		if (capture_queue(cap, i) < 0)
			goto fail;
	}
	if (xioctl(cap->fd, VIDIOC_STREAMON, &type) < 0) {
		log_msg("rk_lcd_preview: VIDIOC_STREAMON failed: %s\n",
			strerror(errno));
		goto fail;
	}

	log_msg("rk_lcd_preview: %s %ux%u NV12 stride=%u bufs=%u\n", dev,
		cap->width, cap->height, cap->bytesperline, cap->nbufs);
	return 0;

fail:
	capture_close(cap);
	return -1;
}

static int capture_dequeue(struct capture *cap, unsigned int *idx,
			   const uint8_t **y_plane)
{
	struct v4l2_buffer buf;
	struct v4l2_plane planes[VIDEO_MAX_PLANES];
	struct pollfd pfd;

	memset(&buf, 0, sizeof(buf));
	memset(planes, 0, sizeof(planes));

	pfd.fd = cap->fd;
	pfd.events = POLLIN;
	pfd.revents = 0;
	int pr = poll(&pfd, 1, 500);
	if (pr < 0) {
		if (errno == EINTR)
			return -2;
		return -1;
	}
	if (pr == 0)
		return 0;

	buf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	buf.memory = V4L2_MEMORY_MMAP;
	buf.m.planes = planes;
	buf.length = 1;
	if (xioctl(cap->fd, VIDIOC_DQBUF, &buf) < 0) {
		if (errno == EAGAIN)
			return 0;
		log_msg("rk_lcd_preview: VIDIOC_DQBUF failed: %s\n",
			strerror(errno));
		return -1;
	}
	if (buf.index >= cap->nbufs) {
		log_msg("rk_lcd_preview: bad dq index %u\n", buf.index);
		return -1;
	}
	*idx = buf.index;
	*y_plane = (const uint8_t *)cap->bufs[buf.index].start;
	if (planes[0].data_offset)
		*y_plane += planes[0].data_offset;
	return 1;
}

/*
 * Center-crop the source to the panel's 3:1 aspect ratio and box-filter it
 * down to 192x64.  The VTM19264G8 is a white-background/black-ink ST7567
 * panel: RAM bit 1 is dark ink and RAM bit 0 is white background.  Brighten
 * camera mid-tones a little, then invert the gray value so bright parts stay
 * white while dark parts select black ink dots in the DRM dithering stage.
 */
static void convert_to_fb(uint32_t *dst, const uint8_t *y, unsigned int src_w,
			  unsigned int src_h, unsigned int stride)
{
	unsigned int crop_h = (src_w * LCD_H) / LCD_W;
	unsigned int crop_y0 = (src_h - crop_h) / 2;
	unsigned int x, yy;

	if (crop_h < 1)
		crop_h = 1;
	if (crop_y0 + crop_h > src_h)
		crop_y0 = src_h - crop_h;

	for (yy = 0; yy < LCD_H; yy++) {
		unsigned int sy0 = crop_y0 + (yy * crop_h) / LCD_H;
		unsigned int sy1 = crop_y0 + ((yy + 1) * crop_h) / LCD_H;
		unsigned int sy;

		if (sy1 <= sy0)
			sy1 = sy0 + 1;
		if (sy1 > src_h)
			sy1 = src_h;

		for (x = 0; x < LCD_W; x++) {
			unsigned int sx0 = (x * src_w) / LCD_W;
			unsigned int sx1 = ((x + 1) * src_w) / LCD_W;
			unsigned int sx, sum = 0, cnt = 0, luma, v;

			if (sx1 <= sx0)
				sx1 = sx0 + 1;
			for (sy = sy0; sy < sy1; sy++) {
				const uint8_t *row = y + sy * stride;

				for (sx = sx0; sx < sx1; sx++) {
					sum += row[sx];
					cnt++;
				}
			}
			luma = cnt ? sum / cnt : 0;
			v = (luma * (unsigned int)g_gain_pct) / 100;
			v += (unsigned int)g_offset;
			if (v > 255)
				v = 255;
			v = 255 - v;
			dst[yy * LCD_W + x] =
				((uint32_t)v << 16) | ((uint32_t)v << 8) | v;
		}
	}
}

static uint64_t now_ms(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000ULL + ts.tv_nsec / 1000000ULL;
}

static int parse_args(int argc, char **argv, const char **video_dev,
		      const char **fb_dev, int *fps)
{
	const char *env;
	int c;

	env = getenv("RK_LCD_PREVIEW_DEV");
	*video_dev = (env && env[0]) ? env : DEFAULT_VIDEO_DEV;
	env = getenv("RK_LCD_PREVIEW_FB");
	*fb_dev = (env && env[0]) ? env : DEFAULT_FB_DEV;
	env = getenv("RK_LCD_PREVIEW_FPS");
	*fps = (env && atoi(env) > 0) ? atoi(env) : 10;
	env = getenv("RK_LCD_PREVIEW_GAIN");
	if (env && atoi(env) > 0)
		g_gain_pct = atoi(env);
	env = getenv("RK_LCD_PREVIEW_OFFSET");
	if (env)
		g_offset = atoi(env);
	if (g_offset < 0)
		g_offset = 0;
	if (g_offset > 255)
		g_offset = 255;

	while ((c = getopt(argc, argv, "d:o:f:qh")) != -1) {
		switch (c) {
		case 'd':
			*video_dev = optarg;
			break;
		case 'o':
			*fb_dev = optarg;
			break;
		case 'f':
			*fps = atoi(optarg);
			if (*fps < 1)
				*fps = 1;
			break;
		case 'q':
			g_quiet = 1;
			break;
		case 'h':
		default:
			fprintf(stderr,
				"Usage: %s [-d video_dev] [-o fb_dev] [-f fps] [-q]\n",
				argv[0]);
			return c == 'h' ? 1 : -1;
		}
	}
	return 0;
}

int main(int argc, char **argv)
{
	const char *video_dev, *fb_dev;
	int target_fps;
	int fb_fd = -1;
	uint32_t *frame = NULL;
	struct capture cap;
	uint64_t last_log = 0;
	uint64_t next_frame = 0;
	unsigned long frames = 0;
	int ret;

	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	signal(SIGPIPE, SIG_IGN);

	ret = parse_args(argc, argv, &video_dev, &fb_dev, &target_fps);
	if (ret != 0)
		return ret < 0 ? 1 : 0;

	frame = (uint32_t *)malloc((size_t)LCD_W * LCD_H * sizeof(uint32_t));
	if (!frame) {
		log_msg("rk_lcd_preview: out of memory\n");
		return 1;
	}
	memset(&cap, 0, sizeof(cap));
	cap.fd = -1;

	while (g_running) {
		if (fb_fd < 0) {
			fb_fd = open(fb_dev, O_RDWR | O_CLOEXEC);
			if (fb_fd < 0) {
				log_msg("rk_lcd_preview: open %s failed: %s\n",
					fb_dev, strerror(errno));
				sleep(1);
				continue;
			}
		}
		if (cap.fd < 0) {
			if (capture_open(&cap, video_dev) < 0) {
				sleep(1);
				continue;
			}
			last_log = now_ms();
			next_frame = 0;
		}

		unsigned int idx;
		const uint8_t *y;
		int dq = capture_dequeue(&cap, &idx, &y);

		if (dq < 0) {
			capture_close(&cap);
			usleep(200 * 1000);
			continue;
		}
		if (dq == 0)
			continue;

		uint64_t now = now_ms();
		if (target_fps > 0 && next_frame && now < next_frame) {
			/* Drop stale source frames when the requested FPS is lower. */
			capture_queue(&cap, idx);
			continue;
		}

		convert_to_fb(frame, y, cap.width, cap.height, cap.bytesperline);
		if (lseek(fb_fd, 0, SEEK_SET) < 0) {
			log_msg("rk_lcd_preview: lseek fb failed: %s\n",
				strerror(errno));
			capture_queue(&cap, idx);
			break;
		}
		if (write_all(fb_fd, frame, (size_t)LCD_W * LCD_H * 4) < 0) {
			log_msg("rk_lcd_preview: fb write failed: %s\n",
				strerror(errno));
			capture_queue(&cap, idx);
			break;
		}
		frames++;
		if (target_fps > 0) {
			uint64_t period = 1000ULL / (uint64_t)target_fps;
			if (!next_frame)
				next_frame = now + period;
			else
				next_frame += period;
			if (next_frame < now)
				next_frame = now + period;
		}
		capture_queue(&cap, idx);

		now = now_ms();
		if (now - last_log >= 5000) {
			double sec = (double)(now - last_log) / 1000.0;
			log_msg("rk_lcd_preview: %lu frames, %.1f fps\n", frames,
				sec > 0 ? frames / sec : 0.0);
			frames = 0;
			last_log = now;
		}
	}

	capture_close(&cap);
	if (fb_fd >= 0)
		close(fb_fd);
	free(frame);
	return 0;
}
