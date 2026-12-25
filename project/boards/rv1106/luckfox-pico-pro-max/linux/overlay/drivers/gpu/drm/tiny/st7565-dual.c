// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * DRM driver for a 192x64 monochrome GLCD made of two ST7565 controllers
 * sharing SCLK/MOSI/A0/RESET, selected by CS1/CS2.
 *
 * Target: LuckFox Pico Max (RV1106G3), vendor kernel 5.10.160.
 * API baseline: drivers/gpu/drm/tiny/repaper.c @ v5.10.
 *
 * Design decisions for this board (see rv1106-luckfox-pico-pro-max-ipc.dtsi):
 *  - The SPI controller's native CS pin is NOT muxed (our &spi0 pinctrl-0
 *    contains only spi0m0_clk and spi0m0_mosi). rockchip_spi_set_cs() then
 *    only toggles the SER register, which has no physical effect.
 *  - Both chip selects are ordinary GPIOs driven by this driver.  We do NOT
 *    use SPI_NO_CS: 5.10's spi-rockchip.c only adds SPI_NO_CS to mode_bits
 *    in slave mode, so spi_setup() would reject it with -EINVAL.
 *  - Only DRM_FORMAT_XRGB8888 is exposed (5.10 has no 1bpp fourcc).
 *    XRGB8888 -> gray8 -> 1bpp packing happens in the plane update path.
 *  - The unavoidable part (row-major 1bpp -> ST7565 page/column layout)
 *    lives in st7565_pack_chip().
 */

#include <linux/bitops.h>
#include <linux/delay.h>
#include <linux/dma-buf.h>
#include <linux/dma-mapping.h>
#include <linux/gpio/consumer.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/property.h>
#include <linux/slab.h>
#include <linux/spi/spi.h>
#include <linux/string.h>
#include <asm/unaligned.h>

#include <drm/drm_atomic_helper.h>
#include <drm/drm_connector.h>
#include <drm/drm_damage_helper.h>
#include <drm/drm_drv.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_fb_cma_helper.h>
#include <drm/drm_gem_cma_helper.h>
#include <drm/drm_gem_framebuffer_helper.h>
#include <drm/drm_managed.h>
#include <drm/drm_modes.h>
#include <drm/drm_modeset_helper_vtables.h>
#include <drm/drm_probe_helper.h>
#include <drm/drm_simple_kms_helper.h>

#define ST7565_WIDTH		192
#define ST7565_HEIGHT		64
#define ST7565_CHIP_WIDTH	96	/* columns driven by one chip */
#define ST7565_RAM_WIDTH	132	/* controller DDRAM columns */
#define ST7565_PITCH		(ST7565_WIDTH / 8)	/* 24 B/row, 1bpp */
#define ST7565_PAGES		(ST7565_HEIGHT / 8)	/* 8 pages */
#define ST7565_CHIP_RAM		(ST7565_PAGES * ST7565_CHIP_WIDTH) /* 768 B */
#define ST7565_FB_GRAY		(ST7565_WIDTH * ST7565_HEIGHT)	/* 12288 B */
#define ST7565_TXBUF		8	/* command/address scratch, DMA-safe */
#define ST7565_INIT_SPI_HZ	500000

static bool st7565_dither;
module_param_named(dither, st7565_dither, bool, 0444);
MODULE_PARM_DESC(dither, "Enable 8x8 Bayer ordered dithering (default: off)");

/* ST7565 command set */
#define ST7565_DISPLAY_OFF	0xae
#define ST7565_DISPLAY_ON	0xaf
#define ST7565_SET_START_LINE	0x40
#define ST7565_SET_PAGE	0xb0
#define ST7565_SET_COL_HI	0x10
#define ST7565_SET_COL_LO	0x00
#define ST7565_ADC_NORMAL	0xa0
#define ST7565_ADC_REVERSE	0xa1
#define ST7565_SHL_NORMAL	0xc0
#define ST7565_SHL_REVERSE	0xc8
#define ST7565_BIAS_1_9	0xa2
#define ST7565_BIAS_1_7	0xa3
#define ST7565_POWER_OFF	0x28
#define ST7565_POWER_ON		0x2f
#define ST7565_REG_RATIO	0x20
#define ST7565_BOOSTER_CMD	0xf8
#define ST7565_BOOSTER_4X	0x00
#define ST7565_BOOSTER_5X	0x01
#define ST7565_EV_CMD		0x81
#define ST7565_ALLPTS_NORMAL	0xa4
#define ST7565_INVERSE_OFF	0xa6
#define ST7565_SW_RESET		0xe2
#define ST7565_READ_MODIFY_WRITE	0xe0

struct st7565_dual {
	struct drm_device drm;
	struct drm_simple_display_pipe pipe;
	struct drm_connector connector;
	const struct drm_display_mode *mode;
	struct spi_device *spi;

	struct gpio_descs *cs;		/* exactly 2 entries: CS1, CS2 */
	struct gpio_desc *dc;
	struct gpio_desc *reset;

	/* Serialises txbuf / shadow / chip_buf / gray8 and the CS GPIOs. */
	struct mutex hw_lock;

	u8 column_offset;		/* SEG start inside the 132-column RAM */
	u8 contrast;
	u8 bias;
	u8 adc;
	u8 shl;
	u8 regulator_ratio;
	u8 booster;
	bool has_booster;
	bool enabled;
	bool have_last;
	u32 max_spi_hz;

	u8 *txbuf;			/* DMA-safe scratch for commands/addresses */
	u8 *shadow;			/* 1bpp row-major, ST7565_PITCH * 64 */
	u8 *chip_buf;			/* page/column layout, 2 x 768 B */
	u8 *gray8;			/* preallocated XRGB8888->gray8 target */
	u8 *last_shadow;		/* skip identical frame refreshes */
};

static inline struct st7565_dual *drm_to_st7565(struct drm_device *drm)
{
	return container_of(drm, struct st7565_dual, drm);
}

/* ---------- low level: manual CS + A0(dc) + SPI ---------- */

/*
 * All helpers below assume s->hw_lock is held by the caller.
 *
 * gpiod uses logical values: 1 = asserted.  With GPIO_ACTIVE_LOW in DT
 * this drives the physical line low, which selects the chip.
 */
static void st7565_select(struct st7565_dual *s, int chip, bool on)
{
	gpiod_set_value_cansleep(s->cs->desc[chip], on ? 1 : 0);
}

/* Both chip selects are inactive before selecting one chip. */
static void st7565_deselect_all(struct st7565_dual *s)
{
	st7565_select(s, 0, false);
	st7565_select(s, 1, false);
}

/* Caller holds the chip selected.  data selects A0/DC level. */
static int st7565_spi_write(struct st7565_dual *s, bool data,
			    const void *buf, size_t len)
{
	gpiod_set_value_cansleep(s->dc, data ? 1 : 0);
	udelay(1);
	return spi_write(s->spi, buf, len);
}

/*
 * spi.h (5.10) requires tx_buf to be dma-safe memory.  Never pass a stack
 * variable here: rockchip_spi_can_dma() maps xfer->tx_sg for transfers
 * >= fifo_len, and vendor kernels may differ in when they enable DMA.
 */
static int st7565_cmd(struct st7565_dual *s, int chip, u8 cmd)
{
	int ret;

	s->txbuf[0] = cmd;
	st7565_deselect_all(s);
	st7565_select(s, chip, true);
	ret = st7565_spi_write(s, false, s->txbuf, 1);
	st7565_select(s, chip, false);
	return ret;
}

#define CMD(c) do {					\
	ret = st7565_cmd(s, chip, (c));		\
	if (ret)					\
		return ret;				\
} while (0)

/* Reference hookup: CS1 (index 1) drives the right half, CS2 (index 0)
 * drives the left half.  Match the vendor example order: right first. */
static const int st7565_chip_order[2] = { 1, 0 };

static int st7565_config_chip(struct st7565_dual *s, int chip)
{
	int ret;

	CMD(s->bias);			/* 1/9 bias */
	CMD(s->regulator_ratio);	/* 0x24 */
	if (s->has_booster) {
		/* ST7565S/ST7567 Set Booster; original ST7565 has no
		 * such command (0xF8 is its Test command), so keep it
		 * disabled unless the board DT explicitly enables it. */
		CMD(ST7565_BOOSTER_CMD);
		CMD(s->booster);
	}
	CMD(ST7565_EV_CMD);		/* electronic volume mode */
	CMD(s->contrast & 0x3f);	/* 0x29 */
	CMD(s->adc);			/* SEG normal */
	CMD(s->shl);			/* COM scan reverse */
	CMD(ST7565_POWER_ON);		/* booster + regulator + follower on */
	CMD(ST7565_SET_START_LINE | 0);
	CMD(ST7565_READ_MODIFY_WRITE);
	return 0;
}
#undef CMD

static int st7565_set_pos(struct st7565_dual *s, int chip,
			  unsigned int page, unsigned int col)
{
	int ret;

	s->txbuf[0] = ST7565_SET_PAGE | (page & 0x0f);
	s->txbuf[1] = ST7565_SET_COL_LO | (col & 0x0f);
	s->txbuf[2] = ST7565_SET_COL_HI | ((col >> 4) & 0x0f);

	st7565_deselect_all(s);
	st7565_select(s, chip, true);
	ret = st7565_spi_write(s, false, s->txbuf, 3);
	st7565_select(s, chip, false);
	return ret;
}

/* Initialise the full controller DDRAM (132 columns x 8 pages) to 0x00,
 * page by page right-then-left as in the reference driver. */
static int st7565_clear_all(struct st7565_dual *s)
{
	unsigned int page, i;
	int ret;

	memset(s->chip_buf, 0, ST7565_RAM_WIDTH);
	for (page = 0; page < ST7565_PAGES; page++) {
		for (i = 0; i < 2; i++) {
			int chip = st7565_chip_order[i];

			st7565_deselect_all(s);
			st7565_select(s, chip, true);
			s->txbuf[0] = ST7565_SET_PAGE | page;
			s->txbuf[1] = ST7565_SET_COL_LO;
			s->txbuf[2] = ST7565_SET_COL_HI;
			ret = st7565_spi_write(s, false, s->txbuf, 3);
			if (!ret)
				ret = st7565_spi_write(s, true, s->chip_buf,
						       ST7565_RAM_WIDTH);
			st7565_select(s, chip, false);
			if (ret)
				return ret;
		}
	}
	return 0;
}

/* ---------- framebuffer -> ST7565 page/column layout ---------- */

/* XRGB8888 -> gray8 without the 5.10 helper's internal, failure-silent
 * per-line kmalloc.  The caller validates size/format and holds hw_lock. */
static void st7565_xrgb8888_to_gray8(u8 *dst, const u8 *src,
				     const struct drm_framebuffer *fb)
{
	unsigned int x, y;

	for (y = 0; y < ST7565_HEIGHT; y++) {
		const u8 *line = src + y * fb->pitches[0];
		u8 *out = dst + y * ST7565_WIDTH;

		for (x = 0; x < ST7565_WIDTH; x++) {
			u32 px = get_unaligned_le32(line + x * 4);
			u8 r = (px >> 16) & 0xff;
			u8 g = (px >> 8) & 0xff;
			u8 b = px & 0xff;

			out[x] = (3 * r + 6 * g + b) / 10;
		}
	}
}

/*
 * s->shadow is 1bpp row-major with bit (x % 8) == pixel (x, y),
 * pitch = ST7565_PITCH (24).  ST7565 RAM is page-major:
 * data[page * 96 + col], bit (y % 8) is pixel
 * (col + chip*96, page*8 + bit).  This reordering is required regardless
 * of which fourcc the plane exposes.
 */
static void st7565_pack_chip(struct st7565_dual *s, int chip)
{
	unsigned int page, col, bit;
	u8 *out = s->chip_buf + chip * ST7565_CHIP_RAM;

	for (page = 0; page < ST7565_PAGES; page++) {
		for (col = 0; col < ST7565_CHIP_WIDTH; col++) {
			u8 byte = 0;

			for (bit = 0; bit < 8; bit++) {
				unsigned int x = chip * ST7565_CHIP_WIDTH + col;
				unsigned int y = page * 8 + bit;
				u8 row = s->shadow[y * ST7565_PITCH + x / 8];

				if (row & BIT(x % 8))
					byte |= BIT(bit);
			}
			*out++ = byte;
		}
	}
}

/* One CS interval per page: 3 address commands then 96 data bytes.
 * Interleave the two chips page by page so left and right halves of the
 * same row are refreshed back-to-back instead of one full half trailing
 * the other by an entire 8-page transfer. */
static int st7565_flush_both(struct st7565_dual *s)
{
	unsigned int page, col0 = s->column_offset;
	unsigned int i;
	int ret = 0;

	st7565_pack_chip(s, 0);
	st7565_pack_chip(s, 1);

	for (page = 0; page < ST7565_PAGES; page++) {
		for (i = 0; i < 2; i++) {
			int chip = st7565_chip_order[i];

			s->txbuf[0] = ST7565_SET_PAGE | page;
			s->txbuf[1] = ST7565_SET_COL_LO | (col0 & 0x0f);
			s->txbuf[2] = ST7565_SET_COL_HI | (col0 >> 4);

			st7565_deselect_all(s);
			st7565_select(s, chip, true);
			ret = st7565_spi_write(s, false, s->txbuf, 3);
			if (!ret)
				ret = st7565_spi_write(s, true,
					s->chip_buf +
					chip * ST7565_CHIP_RAM +
					page * ST7565_CHIP_WIDTH,
					ST7565_CHIP_WIDTH);
			st7565_select(s, chip, false);
			if (ret)
				return ret;
		}
	}
	return 0;
}

/*
 * 8x8 Bayer ordered-dither matrix (0..63).  This is a negative (blue
 * background / white lit pixel) panel: RAM bit 1 turns a pixel white while
 * bit 0 leaves the blue background, so a larger gray8 value selects more
 * lit white dots.
 */
static const u8 st7565_bayer8[8][8] = {
	{  0, 32,  8, 40,  2, 34, 10, 42 },
	{ 48, 16, 56, 24, 50, 18, 58, 26 },
	{ 12, 44,  4, 36, 14, 46,  6, 38 },
	{ 60, 28, 52, 20, 62, 30, 54, 22 },
	{  3, 35, 11, 43,  1, 33,  9, 41 },
	{ 51, 19, 59, 27, 49, 17, 57, 25 },
	{ 15, 47,  7, 39, 13, 45,  5, 37 },
	{ 63, 31, 55, 23, 61, 29, 53, 21 },
};

/* XRGB8888 -> gray8 -> dithered 1bpp row-major, then split to the chips.
 * Caller holds s->hw_lock and a drm_dev_enter() reference. */
static int st7565_fb_dirty_locked(struct st7565_dual *s,
				  struct drm_framebuffer *fb)
{
	struct drm_gem_cma_object *cma_obj;
	const u8 *src;
	struct dma_buf_attachment *import_attach;
	unsigned int xb, y, i;
	int ret = 0;

	if (fb->width != ST7565_WIDTH || fb->height != ST7565_HEIGHT ||
	    fb->format->format != DRM_FORMAT_XRGB8888 ||
	    fb->pitches[0] < ST7565_WIDTH * 4) {
		drm_err_ratelimited(fb->dev,
				    "unsupported framebuffer %ux%u fmt=%08x pitch=%u\n",
				    fb->width, fb->height, fb->format->format,
				    fb->pitches[0]);
		return -EINVAL;
	}

	cma_obj = drm_fb_cma_get_gem_obj(fb, 0);
	if (!cma_obj || !cma_obj->vaddr) {
		drm_err_ratelimited(fb->dev, "framebuffer has no CPU vaddr\n");
		return -EINVAL;
	}
	src = (const u8 *)cma_obj->vaddr + fb->offsets[0];
	import_attach = cma_obj->base.import_attach;

	if (import_attach) {
		ret = dma_buf_begin_cpu_access(import_attach->dmabuf,
					       DMA_FROM_DEVICE);
		if (ret)
			return ret;
	}

	st7565_xrgb8888_to_gray8(s->gray8, src, fb);

	if (import_attach) {
		ret = dma_buf_end_cpu_access(import_attach->dmabuf,
					     DMA_FROM_DEVICE);
		if (ret)
			return ret;
	}

	/* gray8 -> 1bpp row-major with 8x8 Bayer ordered dithering,
	 * first pixel in LSB of the first byte.  A larger gray8 value
	 * selects more lit white dots (RAM bit 1) on this negative panel. */
	for (y = 0; y < ST7565_HEIGHT; y++) {
		for (xb = 0; xb < ST7565_PITCH; xb++) {
			u8 byte = 0;

			for (i = 0; i < 8; i++) {
				unsigned int x = xb * 8 + i;
				unsigned int gray =
					s->gray8[y * ST7565_WIDTH + x];

				if (st7565_dither) {
					unsigned int level =
						(2U * st7565_bayer8[y & 7][x & 7] +
						 1U) * 255U;

					if (gray * 128U > level)
						byte |= BIT(i);
				} else if (gray >= 128) {
					byte |= BIT(i);
				}
			}
			s->shadow[y * ST7565_PITCH + xb] = byte;
		}
	}

	if (s->have_last &&
	    !memcmp(s->shadow, s->last_shadow,
		    ST7565_PITCH * ST7565_HEIGHT))
		return 0;

	memcpy(s->last_shadow, s->shadow, ST7565_PITCH * ST7565_HEIGHT);
	s->have_last = true;
	ret = st7565_flush_both(s);
	if (ret) {
		s->have_last = false;
		s->enabled = false;
	}
	return ret;
}

/* ---------- simple display pipe (5.10 tiny DRM API) ---------- */

static int st7565_set_spi_hz(struct st7565_dual *s, u32 hz)
{
	u32 old_hz = s->spi->max_speed_hz;
	int ret;

	if (old_hz == hz)
		return 0;
	s->spi->max_speed_hz = hz;
	ret = spi_setup(s->spi);
	if (ret)
		s->spi->max_speed_hz = old_hz;
	return ret;
}

static int st7565_hw_enable_commands(struct st7565_dual *s)
{
	int i, ret;
	int left = 0, right = 1;

	s->have_last = false;

	/*
	 * Follow the reference LCD example: hardware reset low 2ms, high
	 * 2ms, then software reset (0xE2) both controllers, display off,
	 * full per-chip configuration, clear, home position, display on.
	 */
	if (s->reset) {
		gpiod_set_value_cansleep(s->reset, 1); /* physical low */
		msleep(2);
		gpiod_set_value_cansleep(s->reset, 0); /* physical high */
		msleep(2);
	}

	st7565_deselect_all(s);
	for (i = 0; i < 2; i++) {
		ret = st7565_cmd(s, st7565_chip_order[i], ST7565_SW_RESET);
		if (ret) {
			drm_err(&s->drm, "ST7565 chip %d sw reset failed: %d\n",
				st7565_chip_order[i], ret);
			return ret;
		}
	}
	msleep(2);

	for (i = 0; i < 2; i++) {
		ret = st7565_cmd(s, st7565_chip_order[i],
				 ST7565_DISPLAY_OFF);
		if (ret) {
			drm_err(&s->drm, "ST7565 chip %d display off failed: %d\n",
				st7565_chip_order[i], ret);
			return ret;
		}
	}

	for (i = 0; i < 2; i++) {
		int chip = st7565_chip_order[i];

		ret = st7565_config_chip(s, chip);
		if (ret) {
			drm_err(&s->drm,
				"ST7565 chip %d config failed: %d\n", chip, ret);
			return ret;
		}
	}

	ret = st7565_clear_all(s);
	if (ret) {
		drm_err(&s->drm, "ST7565 clear failed: %d\n", ret);
		return ret;
	}

	ret = st7565_set_pos(s, right, 0, 0);
	if (!ret)
		ret = st7565_set_pos(s, left, 0, 0);
	if (ret) {
		drm_err(&s->drm, "ST7565 set position failed: %d\n", ret);
		return ret;
	}

	for (i = 0; i < 2; i++) {
		ret = st7565_cmd(s, st7565_chip_order[i], ST7565_DISPLAY_ON);
		if (ret) {
			drm_err(&s->drm, "ST7565 chip %d display on failed: %d\n",
				st7565_chip_order[i], ret);
			return ret;
		}
	}
	return 0;
}

static int st7565_hw_enable(struct st7565_dual *s)
{
	int ret, speed_ret;

	/* Initialize the panel at a conservative SPI clock, then switch to
	 * the normal transfer clock for framebuffer refreshes. */
	ret = st7565_set_spi_hz(s, min_t(u32, s->max_spi_hz,
					  ST7565_INIT_SPI_HZ));
	if (ret) {
		drm_err(&s->drm, "ST7565 init SPI speed setup failed: %d\n", ret);
		return ret;
	}

	ret = st7565_hw_enable_commands(s);

	speed_ret = st7565_set_spi_hz(s, s->max_spi_hz);
	if (speed_ret) {
		drm_err(&s->drm, "ST7565 runtime SPI speed setup failed: %d\n",
			speed_ret);
		if (!ret)
			ret = speed_ret;
	}
	return ret;
}

static void st7565_hw_disable(struct st7565_dual *s)
{
	int i;

	for (i = 0; i < 2; i++)
		st7565_cmd(s, i, ST7565_DISPLAY_OFF);
	for (i = 0; i < 2; i++)
		st7565_cmd(s, i, ST7565_POWER_OFF);
	s->have_last = false;
}

static void st7565_pipe_enable(struct drm_simple_display_pipe *pipe,
			      struct drm_crtc_state *crtc_state,
			      struct drm_plane_state *plane_state)
{
	struct st7565_dual *s = drm_to_st7565(pipe->crtc.dev);
	int ret, idx;

	if (!drm_dev_enter(pipe->crtc.dev, &idx))
		return;

	mutex_lock(&s->hw_lock);
	ret = st7565_hw_enable(s);
	s->enabled = (ret == 0);
	if (ret)
		drm_err(pipe->crtc.dev, "ST7565 enable failed: %d\n", ret);
	mutex_unlock(&s->hw_lock);
	drm_dev_exit(idx);
}

static void st7565_pipe_disable(struct drm_simple_display_pipe *pipe)
{
	struct st7565_dual *s = drm_to_st7565(pipe->crtc.dev);

	/*
	 * This callback is intentionally not protected by drm_dev_enter/exit:
	 * remove() calls drm_dev_unplug() before drm_atomic_helper_shutdown(),
	 * and we still want to send display-off/power-off on driver unload.
	 * The underlying SPI device is still bound while remove() runs.
	 */
	mutex_lock(&s->hw_lock);
	st7565_hw_disable(s);
	s->enabled = false;
	mutex_unlock(&s->hw_lock);
}

static void st7565_pipe_update(struct drm_simple_display_pipe *pipe,
			       struct drm_plane_state *old_state)
{
	struct st7565_dual *s = drm_to_st7565(pipe->crtc.dev);
	struct drm_plane_state *state = pipe->plane.state;
	int idx, ret;

	(void)old_state;
	if (!drm_dev_enter(pipe->crtc.dev, &idx))
		return;

	if (!pipe->crtc.state || !pipe->crtc.state->active ||
	    !state || !state->fb)
		goto out_exit;

	mutex_lock(&s->hw_lock);
	if (!s->enabled) {
		ret = st7565_hw_enable(s);
		if (!ret)
			s->enabled = true;
		else {
			dev_err_ratelimited(&s->spi->dev,
					    "ST7565 re-init failed: %d\n", ret);
			goto out_unlock;
		}
	}

	ret = st7565_fb_dirty_locked(s, state->fb);
	if (ret)
		dev_err_ratelimited(&s->spi->dev, "ST7565 update failed: %d\n",
				    ret);

out_unlock:
	mutex_unlock(&s->hw_lock);
out_exit:
	drm_dev_exit(idx);
}

static const struct drm_simple_display_pipe_funcs st7565_pipe_funcs = {
	.enable = st7565_pipe_enable,
	.disable = st7565_pipe_disable,
	.update = st7565_pipe_update,
	.prepare_fb = drm_gem_fb_simple_display_pipe_prepare_fb,
};

static int st7565_connector_get_modes(struct drm_connector *connector)
{
	struct st7565_dual *s = drm_to_st7565(connector->dev);
	struct drm_display_mode *mode;

	mode = drm_mode_duplicate(connector->dev, s->mode);
	if (!mode)
		return 0;

	drm_mode_set_name(mode);
	mode->type |= DRM_MODE_TYPE_PREFERRED;
	drm_mode_probed_add(connector, mode);

	connector->display_info.width_mm = mode->width_mm;
	connector->display_info.height_mm = mode->height_mm;
	return 1;
}

static const struct drm_connector_helper_funcs st7565_connector_hfuncs = {
	.get_modes = st7565_connector_get_modes,
};

static const struct drm_connector_funcs st7565_connector_funcs = {
	.reset = drm_atomic_helper_connector_reset,
	.fill_modes = drm_helper_probe_single_connector_modes,
	.destroy = drm_connector_cleanup,
	.atomic_duplicate_state = drm_atomic_helper_connector_duplicate_state,
	.atomic_destroy_state = drm_atomic_helper_connector_destroy_state,
};

static struct drm_framebuffer *
st7565_fb_create(struct drm_device *dev, struct drm_file *file_priv,
		 const struct drm_mode_fb_cmd2 *mode_cmd)
{
	if (mode_cmd->pixel_format != DRM_FORMAT_XRGB8888 ||
	    mode_cmd->width != ST7565_WIDTH ||
	    mode_cmd->height != ST7565_HEIGHT ||
	    (mode_cmd->flags & DRM_MODE_FB_INTERLACED))
		return ERR_PTR(-EINVAL);

	return drm_gem_fb_create_with_dirty(dev, file_priv, mode_cmd);
}

static const struct drm_mode_config_funcs st7565_mode_config_funcs = {
	.fb_create = st7565_fb_create,
	.atomic_check = drm_atomic_helper_check,
	.atomic_commit = drm_atomic_helper_commit,
};

static const struct drm_mode_config_helper_funcs st7565_mode_config_helpers = {
	.atomic_commit_tail = drm_atomic_helper_commit_tail_rpm,
};

/* 5.10 has no sub-byte fourcc; only XRGB8888 is exposed. */
static const uint32_t st7565_formats[] = {
	DRM_FORMAT_XRGB8888,
};

static const struct drm_display_mode st7565_mode = {
	DRM_SIMPLE_MODE(ST7565_WIDTH, ST7565_HEIGHT, 80, 30),
};

DEFINE_DRM_GEM_CMA_FOPS(st7565_fops);

static struct drm_driver st7565_driver = {
	.driver_features = DRIVER_GEM | DRIVER_MODESET | DRIVER_ATOMIC,
	.fops = &st7565_fops,
	DRM_GEM_CMA_DRIVER_OPS_VMAP,
	.name = "st7565-dual",
	.desc = "Dual ST7565 192x64 monochrome GLCD",
	.date = "20201201",
	.major = 1,
	.minor = 0,
};

static const struct of_device_id st7565_of_match[] = {
	{ .compatible = "sitronix,st7565-dual" },
	{},
};
MODULE_DEVICE_TABLE(of, st7565_of_match);

static int st7565_parse_dt(struct st7565_dual *s)
{
	struct device *dev = &s->spi->dev;
	u32 val;

	/* logical 0 = deasserted; GPIO_ACTIVE_LOW => physical high */
	s->cs = devm_gpiod_get_array(dev, "panel-cs", GPIOD_OUT_LOW);
	if (IS_ERR(s->cs))
		return PTR_ERR(s->cs);
	if (s->cs->ndescs != 2) {
		dev_err(dev, "panel-cs-gpios needs exactly 2 entries\n");
		return -EINVAL;
	}

	s->dc = devm_gpiod_get(dev, "dc", GPIOD_OUT_LOW);
	if (IS_ERR(s->dc))
		return PTR_ERR(s->dc);

	s->reset = devm_gpiod_get_optional(dev, "reset", GPIOD_OUT_LOW);
	if (IS_ERR(s->reset))
		return PTR_ERR(s->reset);

	/* Panel-dependent defaults; override via DT properties. */
	s->column_offset = 0;
	s->contrast = 0x29;
	s->bias = ST7565_BIAS_1_9;
	s->adc = ST7565_ADC_NORMAL;
	s->shl = ST7565_SHL_REVERSE;
	s->regulator_ratio = ST7565_REG_RATIO | 0x04;
	s->booster = ST7565_BOOSTER_5X;
	s->has_booster = false;

	if (!device_property_read_u32(dev, "sitronix,column-offset", &val)) {
		if (val > ST7565_RAM_WIDTH - ST7565_CHIP_WIDTH) {
			dev_err(dev, "invalid sitronix,column-offset: %u\n", val);
			return -EINVAL;
		}
		s->column_offset = val;
	}
	if (!device_property_read_u32(dev, "sitronix,contrast", &val)) {
		if (val > 0x3f) {
			dev_err(dev, "invalid sitronix,contrast: %u\n", val);
			return -EINVAL;
		}
		s->contrast = val;
	}
	if (!device_property_read_u32(dev, "sitronix,bias", &val)) {
		if (val != ST7565_BIAS_1_9 && val != ST7565_BIAS_1_7) {
			dev_err(dev, "invalid sitronix,bias: 0x%x\n", val);
			return -EINVAL;
		}
		s->bias = val;
	}
	if (!device_property_read_u32(dev, "sitronix,adc", &val)) {
		if (val != ST7565_ADC_NORMAL && val != ST7565_ADC_REVERSE) {
			dev_err(dev, "invalid sitronix,adc: 0x%x\n", val);
			return -EINVAL;
		}
		s->adc = val;
	}
	if (!device_property_read_u32(dev, "sitronix,shl", &val)) {
		if (val != ST7565_SHL_NORMAL && val != ST7565_SHL_REVERSE) {
			dev_err(dev, "invalid sitronix,shl: 0x%x\n", val);
			return -EINVAL;
		}
		s->shl = val;
	}
	if (!device_property_read_u32(dev, "sitronix,regulator-ratio", &val)) {
		if (val < ST7565_REG_RATIO ||
		    val > (ST7565_REG_RATIO | 0x07)) {
			dev_err(dev, "invalid sitronix,regulator-ratio: 0x%x\n",
				val);
			return -EINVAL;
		}
		s->regulator_ratio = val;
	}
	if (!device_property_read_u32(dev, "sitronix,booster", &val)) {
		if (val != ST7565_BOOSTER_4X && val != ST7565_BOOSTER_5X) {
			dev_err(dev, "invalid sitronix,booster: %u\n", val);
			return -EINVAL;
		}
		s->booster = val;
		s->has_booster = true;
	}

	return 0;
}

static int st7565_probe(struct spi_device *spi)
{
	struct device *dev = &spi->dev;
	struct st7565_dual *s;
	struct drm_device *drm;
	int ret;

	if (!dev->coherent_dma_mask) {
		ret = dma_coerce_mask_and_coherent(dev, DMA_BIT_MASK(32));
		if (ret)
			return ret;
	}

	/* Do NOT set SPI_NO_CS: rockchip_spi (5.10) only advertises it in
	 * slave mode, so spi_setup() would fail with -EINVAL.  The native
	 * CS stays unused because its pin is never muxed (see DT).
	 * bits_per_word already defaults to 8 from spi_add_device(). */

	s = devm_drm_dev_alloc(dev, &st7565_driver, struct st7565_dual, drm);
	if (IS_ERR(s))
		return PTR_ERR(s);

	drm = &s->drm;
	s->spi = spi;
	s->max_spi_hz = spi->max_speed_hz;
	if (!s->max_spi_hz) {
		dev_err(dev, "missing spi-max-frequency\n");
		return -EINVAL;
	}
	if (spi->bits_per_word != 8 ||
	    (spi->mode & (SPI_CPOL | SPI_CPHA | SPI_LSB_FIRST))) {
		dev_err(dev, "ST7565 requires 8-bit SPI mode 0\n");
		return -EINVAL;
	}
	s->mode = &st7565_mode;
	mutex_init(&s->hw_lock);

	ret = st7565_parse_dt(s);
	if (ret)
		return ret;

	s->txbuf = drmm_kzalloc(drm, ST7565_TXBUF, GFP_KERNEL);
	s->shadow = drmm_kzalloc(drm, ST7565_PITCH * ST7565_HEIGHT, GFP_KERNEL);
	s->chip_buf = drmm_kzalloc(drm, ST7565_CHIP_RAM * 2, GFP_KERNEL);
	s->gray8 = drmm_kzalloc(drm, ST7565_FB_GRAY, GFP_KERNEL);
	s->last_shadow = drmm_kzalloc(drm, ST7565_PITCH * ST7565_HEIGHT,
				      GFP_KERNEL);
	if (!s->txbuf || !s->shadow || !s->chip_buf || !s->gray8 ||
	    !s->last_shadow)
		return -ENOMEM;

	ret = drmm_mode_config_init(drm);
	if (ret)
		return ret;
	drm->mode_config.funcs = &st7565_mode_config_funcs;
	drm->mode_config.helper_private = &st7565_mode_config_helpers;
	drm->mode_config.min_width = ST7565_WIDTH;
	drm->mode_config.max_width = ST7565_WIDTH;
	drm->mode_config.min_height = ST7565_HEIGHT;
	drm->mode_config.max_height = ST7565_HEIGHT;

	drm_connector_helper_add(&s->connector, &st7565_connector_hfuncs);
	ret = drm_connector_init(drm, &s->connector, &st7565_connector_funcs,
				 DRM_MODE_CONNECTOR_SPI);
	if (ret)
		return ret;

	ret = drm_simple_display_pipe_init(drm, &s->pipe, &st7565_pipe_funcs,
					  st7565_formats,
					  ARRAY_SIZE(st7565_formats),
					  NULL, &s->connector);
	if (ret)
		return ret;

	drm_plane_enable_fb_damage_clips(&s->pipe.plane);

	drm_mode_config_reset(drm);

	spi_set_drvdata(spi, drm);
	ret = drm_dev_register(drm, 0);
	if (ret)
		return ret;

	/* No fbdev emulation: userspace drives the panel through the DRM
	 * KMS atomic API with dumb buffers. */
	return 0;
}

static int st7565_remove(struct spi_device *spi)
{
	struct drm_device *drm = spi_get_drvdata(spi);

	drm_dev_unplug(drm);
	drm_atomic_helper_shutdown(drm);
	return 0;
}

static void st7565_shutdown(struct spi_device *spi)
{
	drm_atomic_helper_shutdown(spi_get_drvdata(spi));
}

static struct spi_driver st7565_spi_driver = {
	.driver = {
		.name = "st7565-dual",
		.owner = THIS_MODULE,
		.of_match_table = st7565_of_match,
	},
	.probe = st7565_probe,
	.remove = st7565_remove,
	.shutdown = st7565_shutdown,
};
module_spi_driver(st7565_spi_driver);

MODULE_DESCRIPTION("DRM driver for dual ST7565 192x64 GLCD (LuckFox Pico Max)");
MODULE_LICENSE("GPL");
