// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * rk_lcd_preview - send a low-resolution camera frame to the 192x64
 * ST7565 dual monochrome framebuffer via the DRM KMS atomic API.
 *
 * Frames come from the RV1106 ISP low-resolution path (rkisp_mainpath_4x4sampling,
 * /dev/video14, 320x180 NV12) so the normal UVC/WebRTC pipelines on the main
 * and self paths keep running. The image is cropped to 3:1, downsampled with
 * a small box filter, brightened, and written into a dumb DRM buffer as
 * XRGB8888. The DRM driver converts it to 8x8 Bayer-dithered 1bpp panel data.
 *
 * This is a negative (blue background / white lit pixel) ST7565 panel, so
 * normal image polarity is used: bright areas become white RAM bits.
 *
 * Test mode (-t): no camera; displays a full-width vertical grayscale
 * gradient plus scrolling grayscale text for dithering/panel diagnostics.
 */

#define _GNU_SOURCE

#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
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
#include <unistd.h>

#define LCD_W 192
#define LCD_H 64
#define NUM_BUFS 3
#define NUM_DRM_BUFS 2
#define DEFAULT_VIDEO_DEV "/dev/video14"
#define DEFAULT_DRM_DEV "/dev/dri/card0"

#ifndef DRM_MODE_CONNECTED
#define DRM_MODE_CONNECTED 1
#endif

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

struct drm_buf {
	uint32_t handle;
	uint32_t fb_id;
	uint32_t pitch;
	uint64_t size;
	void *map;
};

struct drm_display {
	int fd;
	uint32_t crtc_id;
	uint32_t connector_id;
	uint32_t plane_id;
	uint32_t conn_crtc_id_prop;
	uint32_t crtc_active_prop;
	uint32_t crtc_mode_id_prop;
	uint32_t plane_fb_id_prop;
	uint32_t plane_crtc_id_prop;
	uint32_t plane_src_x_prop;
	uint32_t plane_src_y_prop;
	uint32_t plane_src_w_prop;
	uint32_t plane_src_h_prop;
	uint32_t plane_crtc_x_prop;
	uint32_t plane_crtc_y_prop;
	uint32_t plane_crtc_w_prop;
	uint32_t plane_crtc_h_prop;
	uint32_t mode_blob_id;
	struct drm_mode_modeinfo mode;
	struct drm_buf bufs[NUM_DRM_BUFS];
	unsigned int cur;
	int mode_set;
};

struct atomic_req {
	struct drm_mode_atomic atomic;
	uint32_t objs[16];
	uint32_t counts[16];
	uint32_t props[64];
	uint64_t values[64];
	unsigned int nobj;
	unsigned int nprop;
};

static volatile sig_atomic_t g_running = 1;
static int g_quiet;
static int g_gain_pct = 170;	/* brighten mid-tones on reflective LCD */
static int g_offset = 12;
static int g_test;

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
	} while (ret < 0 && errno == EINTR && g_running);
	return ret;
}

static void sleep_retry_ms(unsigned int ms)
{
	while (g_running && ms) {
		unsigned int chunk = ms > 100 ? 100 : ms;

		usleep(chunk * 1000);
		ms -= chunk;
	}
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
	if (fmt.fmt.pix_mp.pixelformat != V4L2_PIX_FMT_NV12 ||
	    cap->width < LCD_W || cap->height < LCD_H || cap->num_planes != 1) {
		log_msg("rk_lcd_preview: unusable fmt %ux%u fourcc=%08x planes=%u\n",
			cap->width, cap->height,
			(uint32_t)fmt.fmt.pix_mp.pixelformat, cap->num_planes);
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
	int pr;

	memset(&buf, 0, sizeof(buf));
	memset(planes, 0, sizeof(planes));

	pfd.fd = cap->fd;
	pfd.events = POLLIN;
	pfd.revents = 0;
	pr = poll(&pfd, 1, 500);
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

/* ---------- DRM KMS atomic output ---------- */

static int drm_get_prop_id(int fd, uint32_t obj_id, uint32_t obj_type,
			   const char *name, uint32_t *out)
{
	struct drm_mode_obj_get_properties gp;
	uint32_t *props = NULL;
	uint64_t *values = NULL;
	uint32_t count = 0, i;
	int ret = -1;

	memset(&gp, 0, sizeof(gp));
	gp.obj_id = obj_id;
	gp.obj_type = obj_type;
	if (xioctl(fd, DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &gp) < 0)
		return -1;
	count = gp.count_props;
	if (!count)
		return -1;
	props = calloc(count, sizeof(*props));
	values = calloc(count, sizeof(*values));
	if (!props || !values)
		goto out;

	memset(&gp, 0, sizeof(gp));
	gp.obj_id = obj_id;
	gp.obj_type = obj_type;
	gp.count_props = count;
	gp.props_ptr = (uint64_t)(uintptr_t)props;
	gp.prop_values_ptr = (uint64_t)(uintptr_t)values;
	if (xioctl(fd, DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &gp) < 0)
		goto out;

	for (i = 0; i < count; i++) {
		struct drm_mode_get_property prop;

		memset(&prop, 0, sizeof(prop));
		prop.prop_id = props[i];
		if (xioctl(fd, DRM_IOCTL_MODE_GETPROPERTY, &prop) < 0)
			continue;
		if (strncmp(prop.name, name, DRM_PROP_NAME_LEN) == 0) {
			*out = props[i];
			ret = 0;
			break;
		}
	}
out:
	free(props);
	free(values);
	return ret;
}

static int drm_buf_create(struct drm_display *d, struct drm_buf *b)
{
	struct drm_mode_create_dumb creq;
	struct drm_mode_map_dumb mreq;
	struct drm_mode_fb_cmd2 fbcmd;

	memset(&creq, 0, sizeof(creq));
	creq.width = LCD_W;
	creq.height = LCD_H;
	creq.bpp = 32;
	if (xioctl(d->fd, DRM_IOCTL_MODE_CREATE_DUMB, &creq) < 0) {
		log_msg("rk_lcd_preview: CREATE_DUMB failed: %s\n",
			strerror(errno));
		return -1;
	}
	b->handle = creq.handle;
	b->pitch = creq.pitch;
	b->size = creq.size;

	memset(&mreq, 0, sizeof(mreq));
	mreq.handle = b->handle;
	if (xioctl(d->fd, DRM_IOCTL_MODE_MAP_DUMB, &mreq) < 0) {
		log_msg("rk_lcd_preview: MAP_DUMB failed: %s\n",
			strerror(errno));
		return -1;
	}
	b->map = mmap(NULL, b->size, PROT_READ | PROT_WRITE, MAP_SHARED,
		      d->fd, mreq.offset);
	if (b->map == MAP_FAILED) {
		b->map = NULL;
		log_msg("rk_lcd_preview: dumb mmap failed: %s\n",
			strerror(errno));
		return -1;
	}
	memset(b->map, 0, b->size);

	memset(&fbcmd, 0, sizeof(fbcmd));
	fbcmd.width = LCD_W;
	fbcmd.height = LCD_H;
	fbcmd.pixel_format = DRM_FORMAT_XRGB8888;
	fbcmd.handles[0] = b->handle;
	fbcmd.pitches[0] = b->pitch;
	fbcmd.offsets[0] = 0;
	if (xioctl(d->fd, DRM_IOCTL_MODE_ADDFB2, &fbcmd) < 0) {
		log_msg("rk_lcd_preview: ADDFB2 failed: %s\n",
			strerror(errno));
		return -1;
	}
	b->fb_id = fbcmd.fb_id;
	return 0;
}

static int atomic_req_add(struct atomic_req *r, uint32_t obj, uint32_t prop,
			  uint64_t value)
{
	if (!r->nobj || r->objs[r->nobj - 1] != obj) {
		if (r->nobj >= sizeof(r->objs) / sizeof(r->objs[0]))
			return -1;
		r->objs[r->nobj] = obj;
		r->counts[r->nobj] = 0;
		r->nobj++;
	}
	if (r->nprop >= sizeof(r->props) / sizeof(r->props[0]))
		return -1;
	r->props[r->nprop] = prop;
	r->values[r->nprop] = value;
	r->nprop++;
	r->counts[r->nobj - 1]++;
	return 0;
}

static int atomic_req_commit(struct drm_display *d, struct atomic_req *r,
			     uint32_t flags)
{
	memset(&r->atomic, 0, sizeof(r->atomic));
	r->atomic.flags = flags;
	r->atomic.count_objs = r->nobj;
	r->atomic.objs_ptr = (uint64_t)(uintptr_t)r->objs;
	r->atomic.count_props_ptr = (uint64_t)(uintptr_t)r->counts;
	r->atomic.props_ptr = (uint64_t)(uintptr_t)r->props;
	r->atomic.prop_values_ptr = (uint64_t)(uintptr_t)r->values;
	if (xioctl(d->fd, DRM_IOCTL_MODE_ATOMIC, &r->atomic) < 0) {
		log_msg("rk_lcd_preview: ATOMIC commit failed: %s\n",
			strerror(errno));
		return -1;
	}
	return 0;
}

static void atomic_req_add_plane(struct atomic_req *r, struct drm_display *d,
				 uint32_t fb_id)
{
	atomic_req_add(r, d->plane_id, d->plane_fb_id_prop, fb_id);
	atomic_req_add(r, d->plane_id, d->plane_crtc_id_prop, d->crtc_id);
	atomic_req_add(r, d->plane_id, d->plane_src_x_prop, 0);
	atomic_req_add(r, d->plane_id, d->plane_src_y_prop, 0);
	atomic_req_add(r, d->plane_id, d->plane_src_w_prop,
		       (uint64_t)LCD_W << 16);
	atomic_req_add(r, d->plane_id, d->plane_src_h_prop,
		       (uint64_t)LCD_H << 16);
	atomic_req_add(r, d->plane_id, d->plane_crtc_x_prop, 0);
	atomic_req_add(r, d->plane_id, d->plane_crtc_y_prop, 0);
	atomic_req_add(r, d->plane_id, d->plane_crtc_w_prop, LCD_W);
	atomic_req_add(r, d->plane_id, d->plane_crtc_h_prop, LCD_H);
}

static int drm_display_open(struct drm_display *d, const char *dev)
{
	struct drm_mode_card_res res;
	uint32_t crtcs[16], connectors[16], encoders[16], fbs[16];
	uint32_t connector_id = 0, crtc_id = 0, plane_id = 0;
	uint32_t crtc_index = 0;
	struct drm_set_client_cap cap;
	struct drm_mode_get_plane_res pres;
	uint32_t planes[16];
	struct drm_mode_create_blob blob;
	struct atomic_req req;
	unsigned int i, j;
	int ret = -1;

	memset(d, 0, sizeof(*d));
	d->fd = -1;

	d->fd = open(dev, O_RDWR | O_CLOEXEC);
	if (d->fd < 0) {
		log_msg("rk_lcd_preview: open %s failed: %s\n", dev,
			strerror(errno));
		return -1;
	}
	if (xioctl(d->fd, DRM_IOCTL_SET_MASTER, 0) < 0) {
		log_msg("rk_lcd_preview: SET_MASTER failed: %s (another DRM master?)\n",
			strerror(errno));
		close(d->fd);
		d->fd = -1;
		return -1;
	}

	memset(&cap, 0, sizeof(cap));
	cap.capability = DRM_CLIENT_CAP_UNIVERSAL_PLANES;
	cap.value = 1;
	if (xioctl(d->fd, DRM_IOCTL_SET_CLIENT_CAP, &cap) < 0)
		log_msg("rk_lcd_preview: SET_CLIENT_CAP universal failed: %s\n",
			strerror(errno));
	memset(&cap, 0, sizeof(cap));
	cap.capability = DRM_CLIENT_CAP_ATOMIC;
	cap.value = 1;
	if (xioctl(d->fd, DRM_IOCTL_SET_CLIENT_CAP, &cap) < 0) {
		log_msg("rk_lcd_preview: SET_CLIENT_CAP atomic failed: %s\n",
			strerror(errno));
		goto fail;
	}

	memset(&res, 0, sizeof(res));
	if (xioctl(d->fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0) {
		log_msg("rk_lcd_preview: GETRESOURCES failed: %s\n",
			strerror(errno));
		goto fail;
	}
	if (res.count_crtcs > 16 || res.count_connectors > 16)
		goto fail;
	memset(&res, 0, sizeof(res));
	res.count_crtcs = 16;
	res.crtc_id_ptr = (uint64_t)(uintptr_t)crtcs;
	res.count_connectors = 16;
	res.connector_id_ptr = (uint64_t)(uintptr_t)connectors;
	res.count_encoders = 16;
	res.encoder_id_ptr = (uint64_t)(uintptr_t)encoders;
	res.count_fbs = 16;
	res.fb_id_ptr = (uint64_t)(uintptr_t)fbs;
	if (xioctl(d->fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0) {
		log_msg("rk_lcd_preview: GETRESOURCES(2) failed: %s\n",
			strerror(errno));
		goto fail;
	}
	if (!res.count_crtcs || !res.count_connectors) {
		log_msg("rk_lcd_preview: no CRTC/connector\n");
		goto fail;
	}
	crtc_id = crtcs[0];

	for (i = 0; i < res.count_connectors && !connector_id; i++) {
		struct drm_mode_get_connector conn;
		struct drm_mode_modeinfo *modes;
		uint32_t mode_count, encoder_id;
		int found = 0;

		memset(&conn, 0, sizeof(conn));
		conn.connector_id = connectors[i];
		if (xioctl(d->fd, DRM_IOCTL_MODE_GETCONNECTOR, &conn) < 0)
			continue;
		if (conn.connection != DRM_MODE_CONNECTED ||
		    !conn.count_modes)
			continue;
		mode_count = conn.count_modes;
		encoder_id = conn.encoder_id;
		modes = calloc(mode_count, sizeof(*modes));
		if (!modes)
			continue;
		memset(&conn, 0, sizeof(conn));
		conn.connector_id = connectors[i];
		conn.count_modes = mode_count;
		conn.modes_ptr = (uint64_t)(uintptr_t)modes;
		if (xioctl(d->fd, DRM_IOCTL_MODE_GETCONNECTOR, &conn) < 0 ||
		    conn.count_modes > mode_count) {
			free(modes);
			continue;
		}
		for (j = 0; j < conn.count_modes; j++) {
			if (modes[j].hdisplay == LCD_W &&
			    modes[j].vdisplay == LCD_H) {
				d->mode = modes[j];
				connector_id = connectors[i];
				found = 1;
				break;
			}
		}
		free(modes);
		if (!found)
			continue;
		if (encoder_id) {
			struct drm_mode_get_encoder enc;

			memset(&enc, 0, sizeof(enc));
			enc.encoder_id = encoder_id;
			if (xioctl(d->fd, DRM_IOCTL_MODE_GETENCODER, &enc) == 0 &&
			    enc.crtc_id)
				crtc_id = enc.crtc_id;
		}
	}
	if (!connector_id) {
		log_msg("rk_lcd_preview: no connected connector with 192x64 mode\n");
		goto fail;
	}
	d->connector_id = connector_id;
	d->crtc_id = crtc_id;
	for (i = 0; i < res.count_crtcs; i++) {
		if (crtcs[i] == crtc_id) {
			crtc_index = i;
			break;
		}
	}

	memset(&pres, 0, sizeof(pres));
	pres.count_planes = 16;
	pres.plane_id_ptr = (uint64_t)(uintptr_t)planes;
	if (xioctl(d->fd, DRM_IOCTL_MODE_GETPLANERESOURCES, &pres) < 0) {
		log_msg("rk_lcd_preview: GETPLANERESOURCES failed: %s\n",
			strerror(errno));
		goto fail;
	}
	for (i = 0; i < pres.count_planes && i < 16; i++) {
		struct drm_mode_get_plane p;
		uint32_t *formats;
		uint32_t fmt_count, k;
		int has_xrgb = 0;

		memset(&p, 0, sizeof(p));
		p.plane_id = planes[i];
		if (xioctl(d->fd, DRM_IOCTL_MODE_GETPLANE, &p) < 0)
			continue;
		if (!(p.possible_crtcs & (1U << crtc_index)))
			continue;
		fmt_count = p.count_format_types;
		if (!fmt_count)
			continue;
		formats = calloc(fmt_count, sizeof(*formats));
		if (!formats)
			continue;
		memset(&p, 0, sizeof(p));
		p.plane_id = planes[i];
		p.count_format_types = fmt_count;
		p.format_type_ptr = (uint64_t)(uintptr_t)formats;
		if (xioctl(d->fd, DRM_IOCTL_MODE_GETPLANE, &p) == 0) {
			for (k = 0; k < p.count_format_types && k < fmt_count; k++) {
				if (formats[k] == DRM_FORMAT_XRGB8888) {
					has_xrgb = 1;
					break;
				}
			}
		}
		free(formats);
		if (has_xrgb) {
			plane_id = planes[i];
			break;
		}
	}
	if (!plane_id) {
		log_msg("rk_lcd_preview: no usable primary plane\n");
		goto fail;
	}
	d->plane_id = plane_id;

	if (drm_get_prop_id(d->fd, d->connector_id, DRM_MODE_OBJECT_CONNECTOR,
			    "CRTC_ID", &d->conn_crtc_id_prop) < 0) {
		log_msg("rk_lcd_preview: missing property CRTC_ID\n");
		goto fail;
	}
#define GET_DRM_PROP(obj, type, name, field) do { \
	if (drm_get_prop_id(d->fd, (obj), (type), (name), &(field)) < 0) { \
		log_msg("rk_lcd_preview: missing property %s\n", (name)); \
		goto fail; \
	} \
} while (0)
	GET_DRM_PROP(d->crtc_id, DRM_MODE_OBJECT_CRTC, "ACTIVE",
		     d->crtc_active_prop);
	GET_DRM_PROP(d->crtc_id, DRM_MODE_OBJECT_CRTC, "MODE_ID",
		     d->crtc_mode_id_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "FB_ID",
		     d->plane_fb_id_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "CRTC_ID",
		     d->plane_crtc_id_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "SRC_X",
		     d->plane_src_x_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "SRC_Y",
		     d->plane_src_y_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "SRC_W",
		     d->plane_src_w_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "SRC_H",
		     d->plane_src_h_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "CRTC_X",
		     d->plane_crtc_x_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "CRTC_Y",
		     d->plane_crtc_y_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "CRTC_W",
		     d->plane_crtc_w_prop);
	GET_DRM_PROP(d->plane_id, DRM_MODE_OBJECT_PLANE, "CRTC_H",
		     d->plane_crtc_h_prop);
#undef GET_DRM_PROP

	memset(&blob, 0, sizeof(blob));
	blob.data = (uint64_t)(uintptr_t)&d->mode;
	blob.length = sizeof(d->mode);
	if (xioctl(d->fd, DRM_IOCTL_MODE_CREATEPROPBLOB, &blob) < 0) {
		log_msg("rk_lcd_preview: CREATEPROPBLOB failed: %s\n",
			strerror(errno));
		goto fail;
	}
	d->mode_blob_id = blob.blob_id;

	for (i = 0; i < NUM_DRM_BUFS; i++) {
		if (drm_buf_create(d, &d->bufs[i]) < 0)
			goto fail;
	}

	memset(&req, 0, sizeof(req));
	atomic_req_add(&req, d->connector_id, d->conn_crtc_id_prop,
		       d->crtc_id);
	atomic_req_add(&req, d->crtc_id, d->crtc_active_prop, 1);
	atomic_req_add(&req, d->crtc_id, d->crtc_mode_id_prop,
		       d->mode_blob_id);
	atomic_req_add_plane(&req, d, d->bufs[0].fb_id);
	if (atomic_req_commit(d, &req, DRM_MODE_ATOMIC_ALLOW_MODESET) < 0)
		goto fail;
	d->cur = 0;
	d->mode_set = 1;
	log_msg("rk_lcd_preview: %s %ux%u XRGB8888 DRM atomic ready\n", dev,
		LCD_W, LCD_H);
	ret = 0;
fail:
	if (ret < 0) {
		for (i = 0; i < NUM_DRM_BUFS; i++) {
			if (d->bufs[i].map)
				munmap(d->bufs[i].map, d->bufs[i].size);
			if (d->bufs[i].fb_id)
				(void)xioctl(d->fd, DRM_IOCTL_MODE_RMFB,
					     &d->bufs[i].fb_id);
			if (d->bufs[i].handle) {
				struct drm_mode_destroy_dumb dreq;

				memset(&dreq, 0, sizeof(dreq));
				dreq.handle = d->bufs[i].handle;
				(void)xioctl(d->fd, DRM_IOCTL_MODE_DESTROY_DUMB,
					     &dreq);
			}
		}
		if (d->mode_blob_id) {
			struct drm_mode_destroy_blob dblob;

			memset(&dblob, 0, sizeof(dblob));
			dblob.blob_id = d->mode_blob_id;
			(void)xioctl(d->fd, DRM_IOCTL_MODE_DESTROYPROPBLOB,
				     &dblob);
		}
		close(d->fd);
		d->fd = -1;
	}
	return ret;
}

static void drm_display_close(struct drm_display *d)
{
	unsigned int i;

	if (d->fd < 0)
		return;
	for (i = 0; i < NUM_DRM_BUFS; i++) {
		if (d->bufs[i].map)
			munmap(d->bufs[i].map, d->bufs[i].size);
		if (d->bufs[i].fb_id)
			(void)xioctl(d->fd, DRM_IOCTL_MODE_RMFB,
				     &d->bufs[i].fb_id);
		if (d->bufs[i].handle) {
			struct drm_mode_destroy_dumb dreq;

			memset(&dreq, 0, sizeof(dreq));
			dreq.handle = d->bufs[i].handle;
			(void)xioctl(d->fd, DRM_IOCTL_MODE_DESTROY_DUMB,
				     &dreq);
		}
	}
	if (d->mode_blob_id) {
		struct drm_mode_destroy_blob dblob;

		memset(&dblob, 0, sizeof(dblob));
		dblob.blob_id = d->mode_blob_id;
		(void)xioctl(d->fd, DRM_IOCTL_MODE_DESTROYPROPBLOB, &dblob);
	}
	close(d->fd);
	memset(d, 0, sizeof(*d));
	d->fd = -1;
}

static int drm_display_present(struct drm_display *d)
{
	struct atomic_req req;
	unsigned int next = d->cur ^ 1;

	memset(&req, 0, sizeof(req));
	atomic_req_add_plane(&req, d, d->bufs[next].fb_id);
	if (atomic_req_commit(d, &req, 0) < 0)
		return -1;
	d->cur = next;
	return 0;
}

/*
 * Center-crop the source to the panel's 3:1 aspect ratio and box-filter it
 * down to 192x64.  The negative panel has blue background / white lit pixels:
 * brighten camera mid-tones and keep normal image polarity so bright areas
 * become white pixels.
 */
static void convert_to_drm(struct drm_buf *buf, const uint8_t *y,
			   unsigned int src_w, unsigned int src_h,
			   unsigned int stride)
{
	unsigned int crop_h = (src_w * LCD_H) / LCD_W;
	unsigned int crop_y0;
	unsigned int x, yy;

	if (crop_h < 1)
		crop_h = 1;
	if (crop_h > src_h) {
		crop_h = src_h;
		crop_y0 = 0;
	} else {
		crop_y0 = (src_h - crop_h) / 2;
	}

	for (yy = 0; yy < LCD_H; yy++) {
		uint32_t *row = (uint32_t *)((uint8_t *)buf->map +
					    yy * buf->pitch);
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
				const uint8_t *yrow = y + sy * stride;

				for (sx = sx0; sx < sx1; sx++) {
					sum += yrow[sx];
					cnt++;
				}
			}
			luma = cnt ? sum / cnt : 0;
			v = (luma * (unsigned int)g_gain_pct) / 100;
			v += (unsigned int)g_offset;
			if (v > 255)
				v = 255;
			row[x] = ((uint32_t)v << 16) |
				 ((uint32_t)v << 8) | v;
		}
	}
}

struct glyph5x3 {
	char ch;
	uint8_t rows[5];
};

static const struct glyph5x3 test_glyphs[] = {
	{ ' ', { 0x0, 0x0, 0x0, 0x0, 0x0 } },
	{ '0', { 0x7, 0x5, 0x5, 0x5, 0x7 } },
	{ '1', { 0x2, 0x6, 0x2, 0x2, 0x7 } },
	{ '2', { 0x7, 0x1, 0x7, 0x4, 0x7 } },
	{ '3', { 0x7, 0x1, 0x7, 0x1, 0x7 } },
	{ '4', { 0x5, 0x5, 0x7, 0x1, 0x1 } },
	{ '5', { 0x7, 0x4, 0x7, 0x1, 0x7 } },
	{ '6', { 0x7, 0x4, 0x7, 0x5, 0x7 } },
	{ '7', { 0x7, 0x1, 0x1, 0x1, 0x1 } },
	{ '8', { 0x7, 0x5, 0x7, 0x5, 0x7 } },
	{ '9', { 0x7, 0x5, 0x7, 0x1, 0x7 } },
	{ 'A', { 0x2, 0x5, 0x7, 0x5, 0x5 } },
	{ 'E', { 0x7, 0x4, 0x7, 0x4, 0x7 } },
	{ 'F', { 0x7, 0x4, 0x7, 0x4, 0x4 } },
	{ 'G', { 0x7, 0x4, 0x5, 0x5, 0x7 } },
	{ 'H', { 0x5, 0x5, 0x7, 0x5, 0x5 } },
	{ 'I', { 0x7, 0x2, 0x2, 0x2, 0x7 } },
	{ 'L', { 0x4, 0x4, 0x4, 0x4, 0x7 } },
	{ 'R', { 0x6, 0x5, 0x6, 0x5, 0x5 } },
	{ 'S', { 0x7, 0x4, 0x7, 0x1, 0x7 } },
	{ 'T', { 0x7, 0x2, 0x2, 0x2, 0x2 } },
	{ 'Y', { 0x5, 0x5, 0x2, 0x2, 0x2 } },
};

static void draw_test_glyph(struct drm_buf *buf, int x, int y, int scale,
			    unsigned int gray, char ch)
{
	uint32_t *row;
	unsigned int i, j, sx, sy;
	const struct glyph5x3 *glyph = NULL;

	for (i = 0; i < sizeof(test_glyphs) / sizeof(test_glyphs[0]); i++) {
		if (test_glyphs[i].ch == ch) {
			glyph = &test_glyphs[i];
			break;
		}
	}
	if (!glyph)
		return;

	for (i = 0; i < 5; i++) {
		for (j = 0; j < 3; j++) {
			if (!(glyph->rows[i] & (1U << (2 - j))))
				continue;
			for (sy = 0; sy < (unsigned int)scale; sy++) {
				int py = y + (int)i * scale + (int)sy;

				if (py < 0 || py >= LCD_H)
					continue;
				row = (uint32_t *)((uint8_t *)buf->map +
						   py * buf->pitch);
				for (sx = 0; sx < (unsigned int)scale; sx++) {
					int px = x + (int)j * scale + (int)sx;
					uint32_t v = ((uint32_t)gray << 16) |
						     ((uint32_t)gray << 8) |
						     gray;

					if (px >= 0 && px < LCD_W)
						row[px] = v;
				}
			}
		}
	}
}

/*
 * Test mode: full-width vertical grayscale gradient (every row uniform across
 * left/right) plus a mid-gray band with horizontally scrolling grayscale text
 * whose level sweeps 32..255.  Useful for checking dithering and half-panel
 * uniformity without the camera.
 */
static void render_test_frame(struct drm_buf *buf, unsigned long frame)
{
	static const char msg[] = "GRAY TEST 0123456789  LEFT RIGHT   ";
	const int scale = 3;
	const int advance = 4 * scale;
	const int text_y = 24;
	const int text_band_y0 = 24;
	const int text_band_y1 = 40;
	const int text_w = (int)(sizeof(msg) - 1) * advance;
	const int scroll = (int)((frame * 4UL) % (unsigned long)text_w);
	const unsigned int text_gray = 32 + (unsigned int)((frame * 8UL) % 224UL);
	unsigned int y, x, rep;
	uint32_t *row;

	for (y = 0; y < LCD_H; y++) {
		unsigned int bg = (y >= (unsigned int)text_band_y0 &&
				   y < (unsigned int)text_band_y1) ?
				  128 : (y * 255U) / (LCD_H - 1);
		uint32_t v = (bg << 16) | (bg << 8) | bg;

		row = (uint32_t *)((uint8_t *)buf->map + y * buf->pitch);
		for (x = 0; x < LCD_W; x++)
			row[x] = v;
	}

	for (rep = 0; rep < 2; rep++) {
		int base = (int)rep * text_w - scroll;
		size_t i;

		for (i = 0; i < sizeof(msg) - 1; i++) {
			int gx = base + (int)i * advance;

			if (gx + advance <= 0 || gx >= LCD_W)
				continue;
			draw_test_glyph(buf, gx, text_y, scale, text_gray, msg[i]);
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
		      const char **drm_dev, int *fps)
{
	const char *env;
	int c;

	env = getenv("RK_LCD_PREVIEW_DEV");
	*video_dev = (env && env[0]) ? env : DEFAULT_VIDEO_DEV;
	env = getenv("RK_LCD_PREVIEW_DRM");
	*drm_dev = (env && env[0]) ? env : DEFAULT_DRM_DEV;
	env = getenv("RK_LCD_PREVIEW_TEST");
	if (env && env[0] && strcmp(env, "0") != 0)
		g_test = 1;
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

	while ((c = getopt(argc, argv, "d:r:f:qth")) != -1) {
		switch (c) {
		case 'd':
			*video_dev = optarg;
			break;
		case 'r':
			*drm_dev = optarg;
			break;
		case 'f':
			*fps = atoi(optarg);
			if (*fps < 1)
				*fps = 1;
			break;
		case 'q':
			g_quiet = 1;
			break;
		case 't':
			g_test = 1;
			break;
		case 'h':
		default:
			fprintf(stderr,
				"Usage: %s [-d video_dev] [-r drm_dev] [-f fps] [-q] [-t test pattern]\n",
				argv[0]);
			return c == 'h' ? 1 : -1;
		}
	}
	return 0;
}

int main(int argc, char **argv)
{
	const char *video_dev, *drm_dev;
	int target_fps;
	struct drm_display drm;
	struct capture cap;
	uint64_t last_log = 0;
	uint64_t next_frame = 0;
	unsigned long frames = 0;
	uint64_t last_dq = 0;
	struct sigaction sa;
	int ret;

	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = on_signal;
	sigemptyset(&sa.sa_mask);
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGTERM, &sa, NULL);
	signal(SIGPIPE, SIG_IGN);

	ret = parse_args(argc, argv, &video_dev, &drm_dev, &target_fps);
	if (ret != 0)
		return ret < 0 ? 1 : 0;

	memset(&cap, 0, sizeof(cap));
	cap.fd = -1;
	memset(&drm, 0, sizeof(drm));
	drm.fd = -1;

	if (g_test) {
		unsigned long test_frames = 0;
		uint64_t test_last_log = 0, test_next = 0;

		while (g_running) {
			if (drm.fd < 0) {
				if (drm_display_open(&drm, drm_dev) < 0) {
					sleep_retry_ms(1000);
					continue;
				}
				test_next = 0;
				test_last_log = now_ms();
			}
			render_test_frame(&drm.bufs[drm.cur ^ 1], test_frames);
			if (drm_display_present(&drm) < 0) {
				drm_display_close(&drm);
				sleep_retry_ms(1000);
				continue;
			}
			test_frames++;
			uint64_t tnow = now_ms();
			if (target_fps > 0) {
				uint64_t period = 1000ULL /
						  (uint64_t)target_fps;
				if (!test_next)
					test_next = tnow + period;
				else
					test_next += period;
				if (test_next < tnow)
					test_next = tnow + period;
				if (test_next > tnow)
					sleep_retry_ms((unsigned int)(test_next - tnow));
			} else {
				sleep_retry_ms(100);
			}
			if (tnow - test_last_log >= 5000 &&
			    tnow >= test_last_log) {
				log_msg("rk_lcd_preview: test %lu frames\n",
					test_frames);
				test_frames = 0;
				test_last_log = tnow;
			}
		}
		drm_display_close(&drm);
		return 0;
	}

	while (g_running) {
		if (drm.fd < 0) {
			if (drm_display_open(&drm, drm_dev) < 0) {
				sleep_retry_ms(1000);
				continue;
			}
		}
		if (cap.fd < 0) {
			if (capture_open(&cap, video_dev) < 0) {
				sleep_retry_ms(1000);
				continue;
			}
			last_log = now_ms();
			last_dq = last_log;
			next_frame = 0;
		}

		unsigned int idx;
		const uint8_t *y;
		int dq = capture_dequeue(&cap, &idx, &y);

		if (dq < 0) {
			capture_close(&cap);
			sleep_retry_ms(200);
			continue;
		}
		if (dq == 0) {
			if (now_ms() - last_dq > 2000) {
				log_msg("rk_lcd_preview: capture stalled, reopening\n");
				capture_close(&cap);
			}
			continue;
		}

		uint64_t now = now_ms();
		last_dq = now;
		if (target_fps > 0 && next_frame && now < next_frame) {
			/* Drop stale source frames when the requested FPS is lower. */
			if (capture_queue(&cap, idx) < 0)
				capture_close(&cap);
			continue;
		}

		convert_to_drm(&drm.bufs[drm.cur ^ 1], y, cap.width, cap.height,
			       cap.bytesperline);
		if (drm_display_present(&drm) < 0) {
			(void)capture_queue(&cap, idx);
			drm_display_close(&drm);
			sleep_retry_ms(1000);
			continue;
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
		if (capture_queue(&cap, idx) < 0) {
			capture_close(&cap);
			sleep_retry_ms(200);
		}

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
	drm_display_close(&drm);
	return 0;
}
