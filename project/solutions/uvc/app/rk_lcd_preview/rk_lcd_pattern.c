// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * rk_lcd_pattern - cycle raw 1-bit test patterns on the dual ST7565
 * 192x64 LCD through DRM KMS.  No Bayer/ordered dithering is used by the
 * driver by default; every pixel is either full on or full off.
 */

#define _GNU_SOURCE

#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#define LCD_W 192
#define LCD_H 64
#define DEFAULT_DRM_DEV "/dev/dri/card0"
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define NUM_DRM_BUFS 2

#ifndef DRM_MODE_CONNECTED
#define DRM_MODE_CONNECTED 1
#endif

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

static volatile sig_atomic_t g_stop;

static void on_signal(int sig)
{
	(void)sig;
	g_stop = 1;
}

static int xioctl(int fd, unsigned long req, void *arg)
{
	int ret;

	do {
		ret = ioctl(fd, req, arg);
	} while (ret < 0 && errno == EINTR && !g_stop);
	return ret;
}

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

#define ADD_PROP(r, obj, prop, val) do { \
	if (atomic_req_add((r), (obj), (prop), (val)) < 0) { \
		fprintf(stderr, "rk_lcd_gray_once: atomic request overflow\n"); \
		return -1; \
	} \
} while (0)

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
		fprintf(stderr, "rk_lcd_gray_once: ATOMIC commit failed: %s\n",
			strerror(errno));
		return -1;
	}
	return 0;
}

static int atomic_req_add_plane(struct atomic_req *r, struct drm_display *d,
				uint32_t fb_id)
{
	if (atomic_req_add(r, d->plane_id, d->plane_fb_id_prop, fb_id) < 0 ||
	    atomic_req_add(r, d->plane_id, d->plane_crtc_id_prop,
			   d->crtc_id) < 0 ||
	    atomic_req_add(r, d->plane_id, d->plane_src_x_prop, 0) < 0 ||
	    atomic_req_add(r, d->plane_id, d->plane_src_y_prop, 0) < 0 ||
	    atomic_req_add(r, d->plane_id, d->plane_src_w_prop,
			   (uint64_t)LCD_W << 16) < 0 ||
	    atomic_req_add(r, d->plane_id, d->plane_src_h_prop,
			   (uint64_t)LCD_H << 16) < 0 ||
	    atomic_req_add(r, d->plane_id, d->plane_crtc_x_prop, 0) < 0 ||
	    atomic_req_add(r, d->plane_id, d->plane_crtc_y_prop, 0) < 0 ||
	    atomic_req_add(r, d->plane_id, d->plane_crtc_w_prop, LCD_W) < 0 ||
	    atomic_req_add(r, d->plane_id, d->plane_crtc_h_prop, LCD_H) < 0)
		return -1;
	return 0;
}

static const char *const pattern_names[] = {
	"all_off",
	"all_on",
	"left_on",
	"right_on",
	"checker_1px",
	"checker_1px_inv",
	"checker_2px",
	"checker_4px",
	"vstripe_1px",
	"hstripe_1px",
	"hstripe_2px",
	"hstripe_4px",
	"vstripe_2px",
	"vstripe_4px",
	"block_checker_16",
	"dot_grid_16",
	"border_2px",
	"checker_1px_frame",
};

static int pattern_pixel(unsigned int pattern, unsigned int x, unsigned int y)
{
	switch (pattern) {
	case 0:
		return 0;
	case 1:
		return 1;
	case 2:
		return x < 96;
	case 3:
		return x >= 96;
	case 4:
		return ((x + y) & 1) == 0;
	case 5:
		return ((x + y) & 1) != 0;
	case 6:
		return (((x >> 1) + (y >> 1)) & 1) == 0;
	case 7:
		return (((x >> 2) + (y >> 2)) & 1) == 0;
	case 8:
		return (x & 1) == 0;
	case 9:
		return (y & 1) == 0;
	case 10:
		return ((y >> 1) & 1) == 0;
	case 11:
		return ((y >> 2) & 1) == 0;
	case 12:
		return ((x >> 1) & 1) == 0;
	case 13:
		return ((x >> 2) & 1) == 0;
	case 14:
		return (((x / 16) + (y / 16)) & 1) == 0;
	case 15:
		return (x % 16) == 0 && (y % 16) == 0;
	case 16:
		return x < 2 || x >= LCD_W - 2 || y < 2 || y >= LCD_H - 2;
	case 17:
		if (x < 2 || x >= LCD_W - 2 || y < 2 || y >= LCD_H - 2)
			return 1;
		return ((x + y) & 1) == 0;
	default:
		return 0;
	}
}

static void fill_pattern(struct drm_buf *b, unsigned int pattern)
{
	unsigned int y, x;

	for (y = 0; y < LCD_H; y++) {
		uint32_t *row = (uint32_t *)((uint8_t *)b->map + y * b->pitch);

		for (x = 0; x < LCD_W; x++)
			row[x] = pattern_pixel(pattern, x, y) ? 0x00ffffff : 0;
	}
}

static int drm_setup(struct drm_display *d, const char *dev, unsigned int pattern)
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

	memset(d, 0, sizeof(*d));
	d->fd = open(dev, O_RDWR | O_CLOEXEC);
	if (d->fd < 0) {
		fprintf(stderr, "rk_lcd_gray_once: open %s failed: %s\n", dev,
			strerror(errno));
		return -1;
	}
	if (xioctl(d->fd, DRM_IOCTL_SET_MASTER, 0) < 0) {
		fprintf(stderr, "rk_lcd_gray_once: SET_MASTER failed: %s\n",
			strerror(errno));
		goto fail;
	}

	memset(&cap, 0, sizeof(cap));
	cap.capability = DRM_CLIENT_CAP_UNIVERSAL_PLANES;
	cap.value = 1;
	(void)xioctl(d->fd, DRM_IOCTL_SET_CLIENT_CAP, &cap);
	memset(&cap, 0, sizeof(cap));
	cap.capability = DRM_CLIENT_CAP_ATOMIC;
	cap.value = 1;
	if (xioctl(d->fd, DRM_IOCTL_SET_CLIENT_CAP, &cap) < 0) {
		fprintf(stderr, "rk_lcd_gray_once: SET_CLIENT_CAP atomic failed: %s\n",
			strerror(errno));
		goto fail;
	}

	memset(&res, 0, sizeof(res));
	if (xioctl(d->fd, DRM_IOCTL_MODE_GETRESOURCES, &res) < 0) {
		fprintf(stderr, "rk_lcd_gray_once: GETRESOURCES failed: %s\n",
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
		fprintf(stderr, "rk_lcd_gray_once: GETRESOURCES(2) failed: %s\n",
			strerror(errno));
		goto fail;
	}
	if (!res.count_crtcs || !res.count_connectors)
		goto fail;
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
		if (conn.connection != DRM_MODE_CONNECTED || !conn.count_modes)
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
		fprintf(stderr, "rk_lcd_gray_once: no connected 192x64 connector\n");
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
		fprintf(stderr, "rk_lcd_gray_once: GETPLANERESOURCES failed: %s\n",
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
		fprintf(stderr, "rk_lcd_gray_once: no usable XRGB8888 plane\n");
		goto fail;
	}
	d->plane_id = plane_id;

	if (drm_get_prop_id(d->fd, d->connector_id, DRM_MODE_OBJECT_CONNECTOR,
			    "CRTC_ID", &d->conn_crtc_id_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->crtc_id, DRM_MODE_OBJECT_CRTC,
			    "ACTIVE", &d->crtc_active_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->crtc_id, DRM_MODE_OBJECT_CRTC,
			    "MODE_ID", &d->crtc_mode_id_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "FB_ID", &d->plane_fb_id_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "CRTC_ID", &d->plane_crtc_id_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "SRC_X", &d->plane_src_x_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "SRC_Y", &d->plane_src_y_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "SRC_W", &d->plane_src_w_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "SRC_H", &d->plane_src_h_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "CRTC_X", &d->plane_crtc_x_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "CRTC_Y", &d->plane_crtc_y_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "CRTC_W", &d->plane_crtc_w_prop) < 0 ||
	    drm_get_prop_id(d->fd, d->plane_id, DRM_MODE_OBJECT_PLANE,
			    "CRTC_H", &d->plane_crtc_h_prop) < 0) {
		fprintf(stderr, "rk_lcd_gray_once: missing DRM atomic property\n");
		goto fail;
	}

	memset(&blob, 0, sizeof(blob));
	blob.data = (uint64_t)(uintptr_t)&d->mode;
	blob.length = sizeof(d->mode);
	if (xioctl(d->fd, DRM_IOCTL_MODE_CREATEPROPBLOB, &blob) < 0) {
		fprintf(stderr, "rk_lcd_gray_once: CREATEPROPBLOB failed: %s\n",
			strerror(errno));
		goto fail;
	}
	d->mode_blob_id = blob.blob_id;

	for (i = 0; i < NUM_DRM_BUFS; i++) {
		struct drm_mode_create_dumb creq;
		struct drm_mode_map_dumb mreq;
		struct drm_mode_fb_cmd2 fbcmd;
		struct drm_buf *b = &d->bufs[i];

		memset(&creq, 0, sizeof(creq));
		creq.width = LCD_W;
		creq.height = LCD_H;
		creq.bpp = 32;
		if (xioctl(d->fd, DRM_IOCTL_MODE_CREATE_DUMB, &creq) < 0) {
			fprintf(stderr, "rk_lcd_gray_once: CREATE_DUMB failed: %s\n",
				strerror(errno));
			goto fail;
		}
		b->handle = creq.handle;
		b->pitch = creq.pitch;
		b->size = creq.size;
		memset(&mreq, 0, sizeof(mreq));
		mreq.handle = b->handle;
		if (xioctl(d->fd, DRM_IOCTL_MODE_MAP_DUMB, &mreq) < 0) {
			fprintf(stderr, "rk_lcd_gray_once: MAP_DUMB failed: %s\n",
				strerror(errno));
			goto fail;
		}
		b->map = mmap(NULL, b->size, PROT_READ | PROT_WRITE,
			      MAP_SHARED, d->fd, mreq.offset);
		if (b->map == MAP_FAILED) {
			b->map = NULL;
			fprintf(stderr, "rk_lcd_gray_once: dumb mmap failed: %s\n",
				strerror(errno));
			goto fail;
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
			fprintf(stderr, "rk_lcd_gray_once: ADDFB2 failed: %s\n",
				strerror(errno));
			goto fail;
		}
		b->fb_id = fbcmd.fb_id;
	}

	fill_pattern(&d->bufs[0], pattern);

	memset(&req, 0, sizeof(req));
	ADD_PROP(&req, d->connector_id, d->conn_crtc_id_prop, d->crtc_id);
	ADD_PROP(&req, d->crtc_id, d->crtc_active_prop, 1);
	ADD_PROP(&req, d->crtc_id, d->crtc_mode_id_prop, d->mode_blob_id);
	if (atomic_req_add_plane(&req, d, d->bufs[0].fb_id) < 0)
		goto fail;
	if (atomic_req_commit(d, &req, DRM_MODE_ATOMIC_ALLOW_MODESET) < 0)
		goto fail;
	d->cur = 0;
	return 0;

fail:
	for (i = 0; i < NUM_DRM_BUFS; i++) {
		if (d->bufs[i].map)
			munmap(d->bufs[i].map, d->bufs[i].size);
	}
	if (d->fd >= 0)
		close(d->fd);
	memset(d, 0, sizeof(*d));
	d->fd = -1;
	return -1;
}

int main(int argc, char **argv)
{
	const char *dev = DEFAULT_DRM_DEV;
	unsigned int interval = 2;
	unsigned int pattern = 0;
	struct sigaction sa;
	struct drm_display drm;
	int ret;

	if (argc > 1)
		dev = argv[1];
	if (argc > 2) {
		char *end;
		unsigned long value;

		errno = 0;
		value = strtoul(argv[2], &end, 0);
		if (errno || end == argv[2] || *end || value < 1 ||
		    value > 60) {
			fprintf(stderr,
				"Usage: %s [drm_dev] [interval_seconds 1..60]\n",
				argv[0]);
			return 1;
		}
		interval = (unsigned int)value;
	}

	memset(&sa, 0, sizeof(sa));
	sa.sa_handler = on_signal;
	sigemptyset(&sa.sa_mask);
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGTERM, &sa, NULL);

	ret = drm_setup(&drm, dev, pattern);
	if (ret)
		return 1;
	printf("rk_lcd_pattern: 192x64 raw 1-bit patterns interval=%us on %s\n",
	       interval, dev);
	printf("rk_lcd_pattern: pattern %u/%zu %s\n", pattern,
	       ARRAY_SIZE(pattern_names), pattern_names[pattern]);
	fflush(stdout);

	ret = 0;
	while (!g_stop) {
		struct atomic_req req;
		unsigned int remaining = interval;
		unsigned int next;

		while (remaining && !g_stop)
			remaining = sleep(remaining);
		if (g_stop)
			break;

		pattern = (pattern + 1) % ARRAY_SIZE(pattern_names);
		next = drm.cur ^ 1;
		fill_pattern(&drm.bufs[next], pattern);

		memset(&req, 0, sizeof(req));
		if (atomic_req_add_plane(&req, &drm,
					 drm.bufs[next].fb_id) < 0) {
			fprintf(stderr,
				"rk_lcd_pattern: atomic request overflow\n");
			ret = 1;
			break;
		}
		if (atomic_req_commit(&drm, &req, 0) < 0) {
			ret = 1;
			break;
		}
		drm.cur = next;
		printf("rk_lcd_pattern: pattern %u/%zu %s\n", pattern,
		       ARRAY_SIZE(pattern_names), pattern_names[pattern]);
		fflush(stdout);
	}

	if (drm.fd >= 0)
		close(drm.fd);
	return ret;
}
