// fluidsynth_rt —— 最小延迟 FluidSynth 用户态合成器示例
// ----------------------------------------------------------------------------
// 设计目标：
//   - FluidSynth 以源码 vendored 在 third_party/fluidsynth，静态链接进本 app，
//     不启用 Buildroot 的 fluidsynth 包（后期可在此 app 内做深度优化）。
//   - 音频输出由本程序直接控制：直接打开 ALSA hw 设备，小 period/buffer、
//     单线程渲染（synth.cpu-cores=1），渲染循环绑定 CPU0 并使用 SCHED_FIFO。
//   - 支持：
//       * 加载 SF2 SoundFont（默认 /usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2）
//       * --midi-file 播放 SMF（使用 FluidSynth 的 sample 时钟，不另起线程）
//       * ALSA sequencer MIDI 输入（aplaymidi -p <client>:0 或外部 MIDI 设备）
//       * 母带 FX（动态最多 12 段参数 EQ + 压缩器）与 FluidSynth master gain 运行中控制：NRPN 0x2000..0x200F / 0x2100..0x213B
//         （ALSA sequencer 与 --midi-file 两条路径均生效）
//       * --seconds 定时退出，打印 XRUN/CPU/延迟统计，方便实时性对比
//
// 运行需要 root/CAP_SYS_NICE（设置 SCHED_FIFO、mlockall）。
// ============================================================================

#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include <fluidsynth.h>

#include <alsa/asoundlib.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
#include <errno.h>
#include <dirent.h>
#include <sys/syscall.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

volatile sig_atomic_t g_stop = 0;

void on_signal(int)
{
    g_stop = 1;
}

constexpr int kEqMaxBands = 12;

enum EqBandType : uint8_t {
    EQ_BAND_PEAKING = 0,
    EQ_BAND_LOW_SHELF = 1,
    EQ_BAND_HIGH_SHELF = 2,
};

struct EqBandSpec {
    int slot = 0; // 0-based internal band index (0..11)
    EqBandType type = EQ_BAND_PEAKING;
    float freq = 1000.0f;
    float gain_db = 0.0f;
    float q = 1.0f;
};

struct Options {
    std::string sf2 = "/usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2";
    std::string device = "hw:CARD=rvacodec,DEV=0";
    unsigned rate = 48000;
    int period_size = 256;  // frames: 256 * 2 = 512 frames = 10.667 ms @ 48 kHz (double buffer)
    unsigned periods = 2;
    int cpu = 0;
    int rt_prio = 80;
    int synth_cores = 1;    // FluidSynth total cores: 1 = only main; 2 = main + mixer worker on CPU2
    int worker_cpu = 0;     // CPU for FluidSynth mixer worker thread(s) when synth_cores > 1
    int polyphony = 64;
    float gain = 0.2f;
    // Master-bus post-processing (after FluidSynth, before ALSA write)
    bool eq_enabled = true;
    float eq_low_db = 0.0f;
    float eq_mid_db = 0.0f;
    float eq_high_db = 0.0f;
    float eq_low_freq = 120.0f;
    float eq_mid_freq = 1000.0f;
    float eq_high_freq = 8000.0f;
    float eq_mid_q = 1.0f;
    std::vector<EqBandSpec> eq_bands; // additional/override dynamic EQ bands (max 12 slots)
    bool comp_enabled = false;
    float comp_threshold_db = -6.0f;
    float comp_ratio = 2.0f;
    float comp_attack_ms = 10.0f;
    float comp_release_ms = 150.0f;
    float comp_knee_db = 6.0f;
    float comp_makeup_db = 0.0f;
    float master_vol_db = 0.0f;  // FluidSynth synth.gain offset in dB vs --gain (-60..+6; 0 = base)
    double seconds = 0.0;
    std::string midi_file;
    bool enable_seq = true;
    std::string seq_name = "fluidsynth_rt";
    std::string virtual_in;       // ALSA loopback playback device, e.g. hw:Loopback,0,0
    int virtual_in_cpu = 0;       // non-RT bridge thread CPU
    bool reverb = true;
    bool chorus = true;
    bool profile = false;
    bool nrpn_log = false;  // debug: print applied master FX NRPN changes
};

class MasterFx
{
public:
    struct EqBandParams {
        bool enabled = false;
        EqBandType type = EQ_BAND_PEAKING;
        float freq = 1000.0f;
        float gain_db = 0.0f;
        float q = 1.0f;
    };

    struct Params {
        bool eq_enabled = true;
        std::array<EqBandParams, kEqMaxBands> eq_bands{};
        bool comp_enabled = false;
        float comp_threshold_db = -6.0f;
        float comp_ratio = 2.0f;
        float comp_attack_ms = 10.0f;
        float comp_release_ms = 150.0f;
        float comp_knee_db = 6.0f;
        float comp_makeup_db = 0.0f;
        float master_vol_db = 0.0f;
        bool master_mute = false;
    };

    struct Biquad {
        bool enabled = false;
        float b0 = 1.0f, b1 = 0.0f, b2 = 0.0f;
        float a1 = 0.0f, a2 = 0.0f;
        float z1[2] = {0.0f, 0.0f};
        float z2[2] = {0.0f, 0.0f};

        inline float process(float x, int ch)
        {
            float y = b0 * x + z1[ch];
            z1[ch] = b1 * x - a1 * y + z2[ch];
            z2[ch] = b2 * x - a2 * y;
            return y;
        }
    };

    bool eq_active = false;
    bool comp_active = false;
    float sample_rate = 48000.0f;
    std::array<Biquad, kEqMaxBands> bands{};
    Params params;
    bool eq_dirty = true;
    bool comp_dirty = true;
    bool master_dirty = true;
    fluid_synth_t *synth_for_gain = nullptr;
    float base_synth_gain = 0.2f;
    float current_synth_gain = 0.2f;
    float target_synth_gain = 0.2f;
    int master_ramp_periods_left = 0;
    float master_ramp_step = 0.0f;

    float comp_threshold_db = -6.0f;
    float comp_ratio = 2.0f;
    float comp_knee_db = 6.0f;
    float comp_makeup_lin = 1.0f;
    float comp_attack_alpha = 0.0f;
    float comp_release_alpha = 1.0f;
    float comp_env = 0.0f;
    float comp_lin_low = 0.0f;

    static inline float fast_log2f(float x)
    {
        if(x <= 1.0e-30f) return -100.0f;
        union { float f; uint32_t u; } v;
        v.f = x;
        int e = (int)((v.u >> 23) & 0xffu) - 127;
        v.u = (v.u & 0x007fffffu) | 0x3f800000u;
        const float m = v.f; /* [1,2) */
        const float y = (m - 1.0f) / (m + 1.0f);
        const float y2 = y * y;
        const float ln_m = 2.0f * y * (1.0f + y2 * (1.0f / 3.0f + y2 * (1.0f / 5.0f
                              + y2 * (1.0f / 7.0f + y2 * (1.0f / 9.0f)))));
        return (float)e + ln_m * 1.4426950408889634f;
    }

    static inline float fast_exp2f(float x)
    {
        static const float pow2_tab[33] = {1.0f, 1.02189715f, 1.04427378f, 1.0671404f, 1.09050773f, 1.11438674f, 1.13878863f, 1.16372486f, 1.18920712f, 1.21524736f, 1.24185781f, 1.26905096f, 1.29683955f, 1.32523664f, 1.35425555f, 1.38390988f, 1.41421356f, 1.44518081f, 1.47682615f, 1.50916443f, 1.54221083f, 1.57598085f, 1.61049033f, 1.64575548f, 1.68179283f, 1.7186193f, 1.75625216f, 1.79470908f, 1.83400809f, 1.87416763f, 1.91520656f, 1.95714412f, 2.0f};
        if(x < -126.0f) x = -126.0f;
        else if(x > 127.0f) x = 127.0f;
        int n = (int)x;
        if((float)n > x) --n;
        float f = x - (float)n;
        float pos = f * 32.0f;
        int idx = (int)pos;
        if(idx < 0) idx = 0;
        else if(idx > 31) idx = 31;
        float frac = pos - (float)idx;
        float mant = pow2_tab[idx] + frac * (pow2_tab[idx + 1] - pow2_tab[idx]);
        union { uint32_t u; float f; } scale;
        scale.u = (uint32_t)(n + 127) << 23;
        return scale.f * mant;
    }

    static inline float clampf(float x, float lo, float hi)
    {
        return x < lo ? lo : (x > hi ? hi : x);
    }

    void clear_states()
    {
        for(int i = 0; i < kEqMaxBands; i++) {
            bands[i].z1[0] = bands[i].z1[1] = 0.0f;
            bands[i].z2[0] = bands[i].z2[1] = 0.0f;
        }
        comp_env = 0.0f;
    }

    void design_peaking(int idx, float freq, float q, float gain_db)
    {
        Biquad &bq = bands[idx];
        if(std::fabs(gain_db) < 0.001f) { bq.enabled = false; return; }
        float f = clampf(freq, 10.0f, 0.45f * sample_rate);
        float qv = clampf(q, 0.1f, 10.0f);
        const double A = std::pow(10.0, (double)gain_db / 40.0);
        const double w0 = 2.0 * M_PI * (double)f / (double)sample_rate;
        const double cw = std::cos(w0);
        const double sw = std::sin(w0);
        const double alpha = sw / (2.0 * qv);
        const double a0 = 1.0 + alpha / A;
        bq.b0 = (float)((1.0 + alpha * A) / a0);
        bq.b1 = (float)((-2.0 * cw) / a0);
        bq.b2 = (float)((1.0 - alpha * A) / a0);
        bq.a1 = (float)((-2.0 * cw) / a0);
        bq.a2 = (float)((1.0 - alpha / A) / a0);
        bq.enabled = true;
    }

    void design_shelf(int idx, float freq, float gain_db, bool high)
    {
        Biquad &bq = bands[idx];
        if(std::fabs(gain_db) < 0.001f) { bq.enabled = false; return; }
        float f = clampf(freq, 10.0f, 0.45f * sample_rate);
        const double A = std::pow(10.0, (double)gain_db / 40.0);
        const double w0 = 2.0 * M_PI * (double)f / (double)sample_rate;
        const double cw = std::cos(w0);
        const double sw = std::sin(w0);
        const double S = 0.7071067811865476;
        const double alpha = sw * 0.5 * std::sqrt((A + 1.0 / A) * (1.0 / S - 1.0) + 2.0);
        const double sqrtA = std::sqrt(A);
        const double twoSqrtAAlpha = 2.0 * sqrtA * alpha;
        double a0, b0, b1, b2, a1, a2;
        if(!high) {
            a0 = (A + 1.0) + (A - 1.0) * cw + twoSqrtAAlpha;
            b0 = A * ((A + 1.0) - (A - 1.0) * cw + twoSqrtAAlpha);
            b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cw);
            b2 = A * ((A + 1.0) - (A - 1.0) * cw - twoSqrtAAlpha);
            a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cw);
            a2 = (A + 1.0) + (A - 1.0) * cw - twoSqrtAAlpha;
        } else {
            a0 = (A + 1.0) - (A - 1.0) * cw + twoSqrtAAlpha;
            b0 = A * ((A + 1.0) + (A - 1.0) * cw + twoSqrtAAlpha);
            b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cw);
            b2 = A * ((A + 1.0) + (A - 1.0) * cw - twoSqrtAAlpha);
            a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cw);
            a2 = (A + 1.0) - (A - 1.0) * cw - twoSqrtAAlpha;
        }
        bq.b0 = (float)(b0 / a0);
        bq.b1 = (float)(b1 / a0);
        bq.b2 = (float)(b2 / a0);
        bq.a1 = (float)(a1 / a0);
        bq.a2 = (float)(a2 / a0);
        bq.enabled = true;
    }

    void configure(unsigned rate, const Options &o)
    {
        sample_rate = (float)rate;
        clear_states();
        params.eq_enabled = o.eq_enabled;
        for(int i = 0; i < kEqMaxBands; i++) params.eq_bands[i] = EqBandParams{};
        // Legacy 3-band layout: slot 1 = low shelf, slot 2 = peaking, slot 3 = high shelf.
        params.eq_bands[0].enabled = true;
        params.eq_bands[0].type = EQ_BAND_LOW_SHELF;
        params.eq_bands[0].freq = o.eq_low_freq;
        params.eq_bands[0].gain_db = o.eq_low_db;
        params.eq_bands[1].enabled = true;
        params.eq_bands[1].type = EQ_BAND_PEAKING;
        params.eq_bands[1].freq = o.eq_mid_freq;
        params.eq_bands[1].gain_db = o.eq_mid_db;
        params.eq_bands[1].q = o.eq_mid_q;
        params.eq_bands[2].enabled = true;
        params.eq_bands[2].type = EQ_BAND_HIGH_SHELF;
        params.eq_bands[2].freq = o.eq_high_freq;
        params.eq_bands[2].gain_db = o.eq_high_db;
        // Dynamic --eq-band specs override/add slot(s), up to 12 total.
        for(const EqBandSpec &spec : o.eq_bands) {
            int idx = spec.slot;
            if(idx < 0 || idx >= kEqMaxBands) continue;
            params.eq_bands[idx].enabled = true;
            params.eq_bands[idx].type = spec.type;
            params.eq_bands[idx].freq = spec.freq;
            params.eq_bands[idx].gain_db = spec.gain_db;
            params.eq_bands[idx].q = spec.q;
        }
        params.comp_enabled = o.comp_enabled;
        params.comp_threshold_db = o.comp_threshold_db;
        params.comp_ratio = o.comp_ratio;
        params.comp_attack_ms = o.comp_attack_ms;
        params.comp_release_ms = o.comp_release_ms;
        params.comp_knee_db = o.comp_knee_db;
        params.comp_makeup_db = o.comp_makeup_db;
        params.master_vol_db = o.master_vol_db;
        params.master_mute = false;
        eq_dirty = true;
        comp_dirty = true;
        master_dirty = true;
        apply_pending(true);
    }

    void apply_eq_params(bool reset_states)
    {
        bool was_enabled[kEqMaxBands];
        for(int i = 0; i < kEqMaxBands; i++) was_enabled[i] = bands[i].enabled;
        if(reset_states) {
            for(int i = 0; i < kEqMaxBands; i++) {
                bands[i].z1[0] = bands[i].z1[1] = 0.0f;
                bands[i].z2[0] = bands[i].z2[1] = 0.0f;
            }
        }
        bool any = false;
        for(int i = 0; i < kEqMaxBands; i++) {
            const EqBandParams &bp = params.eq_bands[i];
            if(params.eq_enabled && bp.enabled) {
                if(bp.type == EQ_BAND_LOW_SHELF) {
                    design_shelf(i, bp.freq, bp.gain_db, false);
                } else if(bp.type == EQ_BAND_HIGH_SHELF) {
                    design_shelf(i, bp.freq, bp.gain_db, true);
                } else {
                    design_peaking(i, bp.freq, bp.q, bp.gain_db);
                }
            } else {
                bands[i].enabled = false;
            }
            if(!bands[i].enabled || !was_enabled[i]) {
                bands[i].z1[0] = bands[i].z1[1] = 0.0f;
                bands[i].z2[0] = bands[i].z2[1] = 0.0f;
            }
            if(bands[i].enabled) any = true;
        }
        eq_active = params.eq_enabled && any;
    }

    void apply_comp_params(bool reset_env)
    {
        bool was_active = comp_active;
        comp_active = params.comp_enabled;
        if(!comp_active) {
            comp_env = 0.0f;
            return;
        }
        comp_threshold_db = params.comp_threshold_db;
        comp_ratio = std::max(1.0f, params.comp_ratio);
        comp_knee_db = std::max(0.0f, params.comp_knee_db);
        comp_makeup_lin = (float)std::pow(10.0, (double)params.comp_makeup_db / 20.0);
        float atk = std::max(0.0f, params.comp_attack_ms);
        float rel = std::max(0.0f, params.comp_release_ms);
        comp_attack_alpha = atk <= 0.0f ? 1.0f
            : (float)(1.0 - std::exp(-1.0 / (0.001 * (double)atk * (double)sample_rate)));
        comp_release_alpha = rel <= 0.0f ? 1.0f
            : (float)(1.0 - std::exp(-1.0 / (0.001 * (double)rel * (double)sample_rate)));
        float low_db = comp_threshold_db - comp_knee_db * 0.5f;
        comp_lin_low = (float)std::pow(10.0, (double)low_db / 20.0);
        if(reset_env || !was_active) comp_env = 0.0f;
    }

    void apply_pending(bool force = false)
    {
        if(eq_dirty || force) {
            apply_eq_params(force);
            eq_dirty = false;
        }
        if(comp_dirty || force) {
            apply_comp_params(force);
            comp_dirty = false;
        }
        if(master_dirty || force) {
            if(synth_for_gain) {
                float new_target = 0.0f;
                if(!params.master_mute) {
                    float factor = (float)std::pow(10.0, (double)params.master_vol_db / 20.0);
                    new_target = base_synth_gain * factor;
                    if(new_target < 0.0f) new_target = 0.0f;
                    else if(new_target > 10.0f) new_target = 10.0f;
                }
                if(std::fabs(new_target - target_synth_gain) > 1.0e-7f) {
                    target_synth_gain = new_target;
                    master_ramp_periods_left = 0; /* start a fresh ramp from current */
                }
                master_dirty = false;
            }
        }
    }

    void attach_synth(fluid_synth_t *synth, float base_gain)
    {
        synth_for_gain = synth;
        base_synth_gain = base_gain;
        master_dirty = true;
        apply_pending();
        current_synth_gain = target_synth_gain;
        master_ramp_periods_left = 0;
        if(synth_for_gain) fluid_synth_set_gain(synth_for_gain, current_synth_gain);
    }

    // Smooth runtime master-gain changes over ~20 ms using the period boundary,
    // avoiding audible clicks/zipper noise from large NRPN jumps.  Startup
    // initial gain is snapped directly in attach_synth().
    void advance_master_gain(float period_ms)
    {
        if(!synth_for_gain) return;
        if(master_ramp_periods_left <= 0) {
            if(std::fabs(current_synth_gain - target_synth_gain) < 1.0e-7f) {
                current_synth_gain = target_synth_gain;
                return;
            }
            int periods = period_ms > 0.0f ? (int)std::ceil(20.0f / period_ms) : 1;
            if(periods < 1) periods = 1;
            master_ramp_step = (target_synth_gain - current_synth_gain) / (float)periods;
            master_ramp_periods_left = periods;
        }
        current_synth_gain += master_ramp_step;
        if(--master_ramp_periods_left <= 0) {
            current_synth_gain = target_synth_gain;
            master_ramp_periods_left = 0;
        }
        if(current_synth_gain < 0.0f) current_synth_gain = 0.0f;
        else if(current_synth_gain > 10.0f) current_synth_gain = 10.0f;
        fluid_synth_set_gain(synth_for_gain, current_synth_gain);
    }

    // NRPN master FX parameters: reserved 14-bit blocks:
    //   0x2000..0x200F: master FX + legacy 3-band aliases
    //   0x2100..0x213B: dynamic EQ bands 1..12 x 5 fields
    // Data Entry is 14-bit: raw = (CC6 MSB << 7) | CC38 LSB (0..16383).
    bool apply_nrpn(uint16_t nrpn, uint16_t raw, bool log)
    {
        if(raw > 16383u) raw = 16383u;
        const float x = (float)raw / 16383.0f;
        auto lin = [x](float lo, float hi) { return lo + (hi - lo) * x; };
        auto lg = [x](float lo, float hi) {
            return (float)((double)lo * std::pow((double)hi / (double)lo, (double)x));
        };

        // Dynamic EQ block: band = 1..12, field = 0 enable / 1 type / 2 freq / 3 gain / 4 Q
        if(nrpn >= 0x2100u && nrpn <= 0x213Bu) {
            uint16_t off = (uint16_t)(nrpn - 0x2100u);
            int idx = (int)(off / 5u);
            int field = (int)(off % 5u);
            EqBandParams &bp = params.eq_bands[idx];
            const char *type_name = "peaking";
            switch(field) {
            case 0:
                bp.enabled = (raw != 0u);
                if(log) printf("[fluid_rt] NRPN 0x%04X eq_band[%d] enable=%s (raw=%u)\n",
                               nrpn, idx + 1, bp.enabled ? "on" : "off", raw);
                break;
            case 1:
                bp.enabled = true;
                if(raw < 5461u) bp.type = EQ_BAND_PEAKING;
                else if(raw < 10923u) bp.type = EQ_BAND_LOW_SHELF;
                else bp.type = EQ_BAND_HIGH_SHELF;
                type_name = bp.type == EQ_BAND_PEAKING ? "peaking" :
                            (bp.type == EQ_BAND_LOW_SHELF ? "low-shelf" : "high-shelf");
                if(log) printf("[fluid_rt] NRPN 0x%04X eq_band[%d] type=%s (raw=%u)\n",
                               nrpn, idx + 1, type_name, raw);
                break;
            case 2:
                bp.enabled = true;
                bp.freq = lg(10.0f, 22000.0f);
                if(log) printf("[fluid_rt] NRPN 0x%04X eq_band[%d] freq=%.1f Hz (raw=%u)\n",
                               nrpn, idx + 1, bp.freq, raw);
                break;
            case 3:
                bp.enabled = true;
                bp.gain_db = lin(-24.0f, 24.0f);
                if(log) printf("[fluid_rt] NRPN 0x%04X eq_band[%d] gain=%.2f dB (raw=%u)\n",
                               nrpn, idx + 1, bp.gain_db, raw);
                break;
            default:
                bp.enabled = true;
                bp.q = lg(0.1f, 10.0f);
                if(log) printf("[fluid_rt] NRPN 0x%04X eq_band[%d] q=%.2f (raw=%u)\n",
                               nrpn, idx + 1, bp.q, raw);
                break;
            }
            eq_dirty = true;
            return true;
        }

        switch(nrpn) {
        case 0x2000: {
            params.eq_enabled = (raw != 0u);
            eq_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X eq_enable=%s (raw=%u)\n",
                           nrpn, params.eq_enabled ? "on" : "off", raw);
            return true;
        }
        case 0x2001: {
            params.eq_bands[0].enabled = true;
            params.eq_bands[0].gain_db = lin(-24.0f, 24.0f);
            eq_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X eq_low_db=%.2f dB (raw=%u)\n",
                           nrpn, params.eq_bands[0].gain_db, raw);
            return true;
        }
        case 0x2002: {
            params.eq_bands[1].enabled = true;
            params.eq_bands[1].gain_db = lin(-24.0f, 24.0f);
            eq_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X eq_mid_db=%.2f dB (raw=%u)\n",
                           nrpn, params.eq_bands[1].gain_db, raw);
            return true;
        }
        case 0x2003: {
            params.eq_bands[2].enabled = true;
            params.eq_bands[2].gain_db = lin(-24.0f, 24.0f);
            eq_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X eq_high_db=%.2f dB (raw=%u)\n",
                           nrpn, params.eq_bands[2].gain_db, raw);
            return true;
        }
        case 0x2004: {
            params.eq_bands[0].enabled = true;
            params.eq_bands[0].freq = lg(10.0f, 22000.0f);
            eq_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X eq_low_freq=%.1f Hz (raw=%u)\n",
                           nrpn, params.eq_bands[0].freq, raw);
            return true;
        }
        case 0x2005: {
            params.eq_bands[1].enabled = true;
            params.eq_bands[1].freq = lg(10.0f, 22000.0f);
            eq_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X eq_mid_freq=%.1f Hz (raw=%u)\n",
                           nrpn, params.eq_bands[1].freq, raw);
            return true;
        }
        case 0x2006: {
            params.eq_bands[2].enabled = true;
            params.eq_bands[2].freq = lg(10.0f, 22000.0f);
            eq_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X eq_high_freq=%.1f Hz (raw=%u)\n",
                           nrpn, params.eq_bands[2].freq, raw);
            return true;
        }
        case 0x2007: {
            params.eq_bands[1].enabled = true;
            params.eq_bands[1].q = lg(0.1f, 10.0f);
            eq_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X eq_mid_q=%.2f (raw=%u)\n",
                           nrpn, params.eq_bands[1].q, raw);
            return true;
        }
        case 0x2008: {
            params.comp_enabled = (raw != 0u);
            comp_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X comp_enable=%s (raw=%u)\n",
                           nrpn, params.comp_enabled ? "on" : "off", raw);
            return true;
        }
        case 0x2009: {
            params.comp_threshold_db = lin(-60.0f, 0.0f);
            comp_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X comp_threshold=%.2f dBFS (raw=%u)\n",
                           nrpn, params.comp_threshold_db, raw);
            return true;
        }
        case 0x200A: {
            params.comp_ratio = lin(1.0f, 20.0f);
            comp_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X comp_ratio=%.2f (raw=%u)\n",
                           nrpn, params.comp_ratio, raw);
            return true;
        }
        case 0x200B: {
            params.comp_attack_ms = lg(0.01f, 1000.0f);
            comp_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X comp_attack=%.2f ms (raw=%u)\n",
                           nrpn, params.comp_attack_ms, raw);
            return true;
        }
        case 0x200C: {
            params.comp_release_ms = lg(1.0f, 5000.0f);
            comp_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X comp_release=%.2f ms (raw=%u)\n",
                           nrpn, params.comp_release_ms, raw);
            return true;
        }
        case 0x200D: {
            params.comp_knee_db = lin(0.0f, 24.0f);
            comp_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X comp_knee=%.2f dB (raw=%u)\n",
                           nrpn, params.comp_knee_db, raw);
            return true;
        }
        case 0x200E: {
            params.comp_makeup_db = lin(-24.0f, 24.0f);
            comp_dirty = true;
            if(log) printf("[fluid_rt] NRPN 0x%04X comp_makeup=%.2f dB (raw=%u)\n",
                           nrpn, params.comp_makeup_db, raw);
            return true;
        }
        case 0x200F: {
            if(raw == 0u) {
                params.master_mute = true;
                params.master_vol_db = -60.0f;
                master_dirty = true;
                if(log) printf("[fluid_rt] NRPN 0x%04X master_vol=mute (raw=0)\n", nrpn);
            } else {
                params.master_mute = false;
                params.master_vol_db = lin(-60.0f, 6.0f);
                master_dirty = true;
                if(log) printf("[fluid_rt] NRPN 0x%04X master_vol=%.2f dB (raw=%u)\n",
                               nrpn, params.master_vol_db, raw);
            }
            return true;
        }
        default:
            return false;
        }
    }

    inline float compress_gain(float l, float r)
    {
        float peak = std::fabs(l);
        float ar = std::fabs(r);
        if(ar > peak) peak = ar;
        float alpha = (peak > comp_env) ? comp_attack_alpha : comp_release_alpha;
        comp_env += (peak - comp_env) * alpha;
        if(comp_env <= comp_lin_low) {
            if(comp_env < 1.0e-12f) comp_env = 0.0f; /* avoid denormals on silence */
            return comp_makeup_lin;
        }
        float gain = comp_makeup_lin;
        if(comp_env > 1.0e-12f) {
            float env_db = 6.020599913f * fast_log2f(comp_env); /* 20/log(10) */
            float over = env_db - comp_threshold_db;
            float half_knee = comp_knee_db * 0.5f;
            float gr_db = 0.0f;
            if(comp_knee_db > 0.0f && over > -half_knee && over < half_knee) {
                float t = over + half_knee;
                gr_db = (1.0f - 1.0f / comp_ratio) * (t * t) / (2.0f * comp_knee_db);
            } else if(over > 0.0f) {
                gr_db = (1.0f - 1.0f / comp_ratio) * over;
            }
            if(gr_db > 0.0f) {
                gain *= fast_exp2f(-gr_db * 0.16609640474436813f); /* -dB * log2(10)/20 */
            }
        }
        return gain;
    }

    void process(int16_t *buf, size_t frames)
    {
        if(!eq_active && !comp_active) return;
        for(size_t i = 0; i < frames; i++) {
            float l = (float)buf[2 * i] * (1.0f / 32768.0f);
            float r = (float)buf[2 * i + 1] * (1.0f / 32768.0f);
            if(eq_active) {
                for(int b = 0; b < kEqMaxBands; b++) {
                    if(bands[b].enabled) {
                        l = bands[b].process(l, 0);
                        r = bands[b].process(r, 1);
                    }
                }
            }
            if(comp_active) {
                float g = compress_gain(l, r);
                l *= g;
                r *= g;
            }
            l = clampf(l, -1.0f, 1.0f);
            r = clampf(r, -1.0f, 1.0f);
            float fl = l * 32768.0f;
            float fr = r * 32768.0f;
            long il = (long)(fl + (fl >= 0.0f ? 0.5f : -0.5f));
            long ir = (long)(fr + (fr >= 0.0f ? 0.5f : -0.5f));
            if(il > 32767L) il = 32767L; else if(il < -32768L) il = -32768L;
            if(ir > 32767L) ir = 32767L; else if(ir < -32768L) ir = -32768L;
            buf[2 * i] = (int16_t)il;
            buf[2 * i + 1] = (int16_t)ir;
        }
        /* Flush inaudible biquad tails to zero so the filter never enters
         * slow VFP denormal arithmetic during long silence. */
        if(eq_active) {
            for(int b = 0; b < kEqMaxBands; b++) {
                if(!bands[b].enabled) continue;
                for(int ch = 0; ch < 2; ch++) {
                    if(std::fabs(bands[b].z1[ch]) < 1.0e-20f) bands[b].z1[ch] = 0.0f;
                    if(std::fabs(bands[b].z2[ch]) < 1.0e-20f) bands[b].z2[ch] = 0.0f;
                }
            }
        }
    }
};

void print_usage(const char *prog)
{
    fprintf(stderr,
            "Usage: %s [options]\n"
            "  --sf2 PATH          SoundFont file (default: /usr/local/fluidsynth/soundfonts/GeneralUser-GS.sf2)\n"
            "  --device PCM        ALSA playback PCM (default: hw:CARD=rvacodec,DEV=0)\n"
            "  --headphones        RPi2 legacy shortcut for --device hw:CARD=Headphones,DEV=0\n"
            "  --rate HZ           Sample rate (default: 48000)\n"
            "  --period-size N     Frames per audio period (default: 256 => 5.333ms at 48k; HW min 64)\n"
            "  --periods N         Number of periods in ALSA buffer (default: 2 => 10.667ms buffer)\n"
            "  --cpu N             Pin render thread to CPU N (default: 0)\n"
            "  --priority N        SCHED_FIFO priority (default: 80, use 0 to disable)\n"
            "  --synth-cores N     FluidSynth synth.cpu-cores (default: 1 = single render thread;\n"
            "                      2 = main + 1 mixer worker; on single-core RV1106 keep 1)\n"
            "  --worker-cpu N      CPU to pin FluidSynth mixer worker(s) when synth-cores>1 (default: 0)\n"
            "  --polyphony N       FluidSynth max voices (default: 64 for RV1106 single-core; lower = less CPU)\n"
            "  --gain G            FluidSynth synth.gain (default: 0.2)\n"
            "  --eq / --no-eq      Master EQ, up to 12 dynamic bands (default: on, 3 legacy bands;\n"
            "                      bypassed when all active band gains are 0 dB)\n"
            "  --eq-band SLOT:TYPE:FREQ:GAIN:Q  Add/configure EQ band (SLOT 1..12; TYPE p/ls/hs;\n"
            "                      e.g. --eq-band 4:p:250:3:1.4; repeatable up to 12 bands)\n"
            "  --eq-low-db G       Band 1 low-shelf gain in dB (default: 0; corner 120 Hz)\n"
            "  --eq-mid-db G       Mid peaking gain in dB (default: 0; 1 kHz Q=1)\n"
            "  --eq-high-db G      High-shelf gain in dB (default: 0; corner 8 kHz)\n"
            "  --eq-low-freq HZ    Low-shelf corner frequency (default: 120)\n"
            "  --eq-mid-freq HZ    Mid peaking center frequency (default: 1000)\n"
            "  --eq-high-freq HZ   High-shelf corner frequency (default: 8000)\n"
            "  --eq-mid-q Q        Mid peaking Q (default: 1.0)\n"
            "  --comp / --no-comp  Master stereo-linked compressor (default: off)\n"
            "  --comp-threshold-db D  Compressor threshold dBFS (default: -6)\n"
            "  --comp-ratio R      Compressor ratio >=1 (default: 2)\n"
            "  --comp-attack-ms MS Compressor attack time in ms (default: 10)\n"
            "  --comp-release-ms MS Compressor release time in ms (default: 150)\n"
            "  --comp-knee-db DB   Compressor soft knee width in dB (default: 6)\n"
            "  --comp-makeup-db DB Compressor makeup gain in dB (default: 0)\n"
            "  --master-vol-db DB  FluidSynth master gain offset dB vs --gain, -60..+6 (default: 0)\n"
            "  FX NRPN control      NRPN 0x2000..0x200F (CC99=64, CC98=0..15; see README §10.1)\n"
            "  --seconds S         Stop after S seconds (default: 0 = until Ctrl-C/player done)\n"
            "  --midi-file FILE    Play Standard MIDI File using FluidSynth sample clock\n"
            "  --no-seq            Do not open ALSA sequencer MIDI input port\n"
            "  --seq-name NAME     ALSA sequencer port name (default: fluidsynth_rt)\n"
            "  --virtual-in DEV    Expose final mix via ALSA loopback playback DEV (e.g. hw:Loopback,0,0);\n"
            "                      non-RT bridge feeds loopback capture side hw:Loopback,1,0\n"
            "  --virtual-in-cpu N  CPU for virtual-in bridge thread (default: 0)\n"
            "  --no-reverb         Disable FluidSynth reverb\n"
            "  --no-chorus         Disable FluidSynth chorus\n"
            "  --profile           Collect per-period render/write timing and XRUN details\n"
            "  --nrpn-log          Print applied master FX NRPN changes (debug)\n"
            "  --help              Show this help\n",
            prog);
}

bool parse_int(const char *s, long &out)
{
    char *end = nullptr;
    errno = 0;
    long v = strtol(s, &end, 0);
    if(errno != 0 || end == s || *end != '\0') return false;
    out = v;
    return true;
}

bool parse_double(const char *s, double &out)
{
    char *end = nullptr;
    errno = 0;
    double v = strtod(s, &end);
    if(errno != 0 || end == s || *end != '\0' || !std::isfinite(v)) return false;
    out = v;
    return true;
}

bool parse_eq_band_spec(const char *s, EqBandSpec &out)
{
    std::vector<std::string> tok;
    std::string cur;
    for(const char *p = s;; ++p) {
        if(*p == ':' || *p == '\0') {
            tok.push_back(cur);
            cur.clear();
            if(*p == '\0') break;
        } else {
            cur.push_back(*p);
        }
    }
    if(tok.size() != 5) return false;
    long slot = 0;
    if(!parse_int(tok[0].c_str(), slot) || slot < 1 || slot > kEqMaxBands) return false;
    std::string ty = tok[1];
    for(char &c : ty) c = (char)std::tolower((unsigned char)c);
    EqBandType type;
    if(ty == "p" || ty == "peak" || ty == "peaking") type = EQ_BAND_PEAKING;
    else if(ty == "ls" || ty == "lowshelf" || ty == "low-shelf" || ty == "low_shelf") type = EQ_BAND_LOW_SHELF;
    else if(ty == "hs" || ty == "highshelf" || ty == "high-shelf" || ty == "high_shelf") type = EQ_BAND_HIGH_SHELF;
    else return false;
    double freq = 0.0, gain = 0.0, q = 0.0;
    if(!parse_double(tok[2].c_str(), freq) || freq < 10.0 || freq > 22000.0) return false;
    if(!parse_double(tok[3].c_str(), gain) || gain < -24.0 || gain > 24.0) return false;
    if(!parse_double(tok[4].c_str(), q) || q < 0.1 || q > 10.0) return false;
    out.slot = (int)slot - 1;
    out.type = type;
    out.freq = (float)freq;
    out.gain_db = (float)gain;
    out.q = (float)q;
    return true;
}

bool parse_options(int argc, char **argv, Options &o)
{
    for(int i = 1; i < argc; i++) {
        const char *a = argv[i];
        auto need = [&](const char *opt) -> const char * {
            if(i + 1 >= argc) {
                fprintf(stderr, "error: %s needs a value\n", opt);
                return nullptr;
            }
            return argv[++i];
        };
        if(strcmp(a, "--help") == 0 || strcmp(a, "-h") == 0) {
            print_usage(argv[0]);
            exit(0);
        }
        else if(strcmp(a, "--sf2") == 0) {
            const char *v = need(a); if(!v) return false; o.sf2 = v;
        }
        else if(strcmp(a, "--device") == 0) {
            const char *v = need(a); if(!v) return false; o.device = v;
        }
        else if(strcmp(a, "--headphones") == 0) {
            o.device = "hw:CARD=Headphones,DEV=0";
        }
        else if(strcmp(a, "--rate") == 0) {
            const char *v = need(a); if(!v) return false;
            long n = 0; if(!parse_int(v, n) || n < 8000 || n > 384000) {
                fprintf(stderr, "error: invalid --rate\n"); return false;
            }
            o.rate = (unsigned)n;
        }
        else if(strcmp(a, "--period-size") == 0) {
            const char *v = need(a); if(!v) return false;
            long n = 0; if(!parse_int(v, n) || n < 16 || n > 4096) {
                fprintf(stderr, "error: invalid --period-size\n"); return false;
            }
            o.period_size = (int)n;
        }
        else if(strcmp(a, "--periods") == 0) {
            const char *v = need(a); if(!v) return false;
            long n = 0; if(!parse_int(v, n) || n < 2 || n > 64) {
                fprintf(stderr, "error: invalid --periods\n"); return false;
            }
            o.periods = (unsigned)n;
        }
        else if(strcmp(a, "--cpu") == 0) {
            const char *v = need(a); if(!v) return false;
            long n = 0; if(!parse_int(v, n) || n < 0 || n > 63) {
                fprintf(stderr, "error: invalid --cpu\n"); return false;
            }
            o.cpu = (int)n;
        }
        else if(strcmp(a, "--priority") == 0) {
            const char *v = need(a); if(!v) return false;
            long n = 0; if(!parse_int(v, n) || n < 0 || n > 99) {
                fprintf(stderr, "error: invalid --priority\n"); return false;
            }
            o.rt_prio = (int)n;
        }
        else if(strcmp(a, "--synth-cores") == 0) {
            const char *v = need(a); if(!v) return false;
            long n = 0; if(!parse_int(v, n) || n < 1 || n > 16) {
                fprintf(stderr, "error: invalid --synth-cores\n"); return false;
            }
            o.synth_cores = (int)n;
        }
        else if(strcmp(a, "--worker-cpu") == 0) {
            const char *v = need(a); if(!v) return false;
            long n = 0; if(!parse_int(v, n) || n < 0 || n > 63) {
                fprintf(stderr, "error: invalid --worker-cpu\n"); return false;
            }
            o.worker_cpu = (int)n;
        }
        else if(strcmp(a, "--polyphony") == 0) {
            const char *v = need(a); if(!v) return false;
            long n = 0; if(!parse_int(v, n) || n < 1 || n > 4096) {
                fprintf(stderr, "error: invalid --polyphony\n"); return false;
            }
            o.polyphony = (int)n;
        }
        else if(strcmp(a, "--gain") == 0) {
            const char *v = need(a); if(!v) return false;
            double d = 0;
            if(!parse_double(v, d) || d <= 0.0 || d > 10.0) {
                fprintf(stderr, "error: invalid --gain\n"); return false;
            }
            o.gain = (float)d;
        }
        else if(strcmp(a, "--eq") == 0) {
            o.eq_enabled = true;
        }
        else if(strcmp(a, "--no-eq") == 0) {
            o.eq_enabled = false;
        }
        else if(strcmp(a, "--eq-band") == 0) {
            const char *v = need(a); if(!v) return false;
            EqBandSpec spec;
            if(!parse_eq_band_spec(v, spec)) {
                fprintf(stderr, "error: invalid --eq-band (SLOT:TYPE:FREQ:GAIN:Q; SLOT 1..12, TYPE p/ls/hs)\n");
                return false;
            }
            o.eq_bands.push_back(spec);
        }
        else if(strncmp(a, "--eq-", 5) == 0) {
            const char *v = need(a); if(!v) return false;
            double d = 0;
            if(!parse_double(v, d)) { fprintf(stderr, "error: invalid %s\n", a); return false; }
            if(strcmp(a, "--eq-low-db") == 0 && d >= -24.0 && d <= 24.0) o.eq_low_db = (float)d;
            else if(strcmp(a, "--eq-mid-db") == 0 && d >= -24.0 && d <= 24.0) o.eq_mid_db = (float)d;
            else if(strcmp(a, "--eq-high-db") == 0 && d >= -24.0 && d <= 24.0) o.eq_high_db = (float)d;
            else if(strcmp(a, "--eq-low-freq") == 0 && d >= 10.0 && d <= 22000.0) o.eq_low_freq = (float)d;
            else if(strcmp(a, "--eq-mid-freq") == 0 && d >= 10.0 && d <= 22000.0) o.eq_mid_freq = (float)d;
            else if(strcmp(a, "--eq-high-freq") == 0 && d >= 10.0 && d <= 22000.0) o.eq_high_freq = (float)d;
            else if(strcmp(a, "--eq-mid-q") == 0 && d >= 0.1 && d <= 10.0) o.eq_mid_q = (float)d;
            else { fprintf(stderr, "error: invalid %s value\n", a); return false; }
        }
        else if(strcmp(a, "--comp") == 0) {
            o.comp_enabled = true;
        }
        else if(strcmp(a, "--no-comp") == 0) {
            o.comp_enabled = false;
        }
        else if(strncmp(a, "--comp-", 7) == 0) {
            const char *v = need(a); if(!v) return false;
            double d = 0;
            if(!parse_double(v, d)) { fprintf(stderr, "error: invalid %s\n", a); return false; }
            if(strcmp(a, "--comp-threshold-db") == 0 && d >= -60.0 && d <= 0.0) o.comp_threshold_db = (float)d;
            else if(strcmp(a, "--comp-ratio") == 0 && d >= 1.0 && d <= 20.0) o.comp_ratio = (float)d;
            else if(strcmp(a, "--comp-attack-ms") == 0 && d >= 0.01 && d <= 1000.0) o.comp_attack_ms = (float)d;
            else if(strcmp(a, "--comp-release-ms") == 0 && d >= 1.0 && d <= 5000.0) o.comp_release_ms = (float)d;
            else if(strcmp(a, "--comp-knee-db") == 0 && d >= 0.0 && d <= 24.0) o.comp_knee_db = (float)d;
            else if(strcmp(a, "--comp-makeup-db") == 0 && d >= -24.0 && d <= 24.0) o.comp_makeup_db = (float)d;
            else { fprintf(stderr, "error: invalid %s value\n", a); return false; }
        }
        else if(strcmp(a, "--master-vol-db") == 0) {
            const char *v = need(a); if(!v) return false;
            double d = 0;
            if(!parse_double(v, d) || d < -60.0 || d > 6.0) {
                fprintf(stderr, "error: invalid --master-vol-db\n"); return false;
            }
            o.master_vol_db = (float)d;
        }
        else if(strcmp(a, "--seconds") == 0) {
            const char *v = need(a); if(!v) return false;
            double d = 0;
            if(!parse_double(v, d) || d < 0.0) {
                fprintf(stderr, "error: invalid --seconds\n"); return false;
            }
            o.seconds = d;
        }
        else if(strcmp(a, "--midi-file") == 0) {
            const char *v = need(a); if(!v) return false; o.midi_file = v;
        }
        else if(strcmp(a, "--no-seq") == 0) {
            o.enable_seq = false;
        }
        else if(strcmp(a, "--seq-name") == 0) {
            const char *v = need(a); if(!v) return false; o.seq_name = v;
        }
        else if(strcmp(a, "--virtual-in") == 0) {
            const char *v = need(a); if(!v) return false; o.virtual_in = v;
        }
        else if(strcmp(a, "--virtual-in-cpu") == 0) {
            const char *v = need(a); if(!v) return false;
            long n = 0; if(!parse_int(v, n) || n < 0 || n > 63) {
                fprintf(stderr, "error: invalid --virtual-in-cpu\n"); return false;
            }
            o.virtual_in_cpu = (int)n;
        }
        else if(strcmp(a, "--no-reverb") == 0) {
            o.reverb = false;
        }
        else if(strcmp(a, "--no-chorus") == 0) {
            o.chorus = false;
        }
        else if(strcmp(a, "--profile") == 0) {
            o.profile = true;
        }
        else if(strcmp(a, "--nrpn-log") == 0) {
            o.nrpn_log = true;
        }
        else {
            fprintf(stderr, "error: unknown option: %s\n", a);
            return false;
        }
    }
    return true;
}

double now_mono_sec()
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

double now_cpu_sec()
{
    struct timespec ts;
    clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

double now_thread_cpu_sec()
{
    struct timespec ts;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

struct ProfileStats {
    static constexpr size_t MAX_SAMPLES = 262144;
    static constexpr size_t TOP_N = 16;
    static constexpr size_t XRUN_N = 32;
    struct Rec {
        uint64_t frame = 0;
        int voices = 0;
        double synth_ms = 0.0;
        double cpu_ms = 0.0;
        double write_ms = 0.0;
        double gap_ms = 0.0;
        uint64_t xruns = 0;
    };

    std::vector<float> v_synth, v_cpu, v_write, v_gap;
    size_t n_samples = 0;
    uint64_t periods = 0;
    double sum_synth = 0.0, sum_cpu = 0.0, sum_write = 0.0;
    double max_synth = 0.0, max_cpu = 0.0, max_write = 0.0, max_gap = 0.0;
    uint64_t over_5ms = 0, over_8ms = 0, over_10ms = 0;
    std::array<Rec, TOP_N> top{};
    size_t top_n = 0;
    std::array<Rec, TOP_N> top_write{};
    size_t top_write_n = 0;
    std::array<Rec, TOP_N> top_gap{};
    size_t top_gap_n = 0;
    std::array<Rec, XRUN_N> xrun_recs{};
    size_t xrun_n = 0;

    void init()
    {
        v_synth.assign(MAX_SAMPLES, 0.0f);
        v_cpu.assign(MAX_SAMPLES, 0.0f);
        v_write.assign(MAX_SAMPLES, 0.0f);
        v_gap.assign(MAX_SAMPLES, 0.0f);
    }

    static double percentile(std::vector<float> v, size_t n, double p)
    {
        if(n == 0) return 0.0;
        v.resize(n);
        std::sort(v.begin(), v.end());
        size_t idx = (size_t)std::llround(p * (double)(n - 1));
        if(idx >= n) idx = n - 1;
        return v[idx];
    }

    void add(const Rec &r)
    {
        periods++;
        sum_synth += r.synth_ms;
        sum_cpu += r.cpu_ms;
        sum_write += r.write_ms;
        if(r.synth_ms > max_synth) max_synth = r.synth_ms;
        if(r.cpu_ms > max_cpu) max_cpu = r.cpu_ms;
        if(r.write_ms > max_write) max_write = r.write_ms;
        if(r.gap_ms > max_gap) max_gap = r.gap_ms;
        if(r.synth_ms > 5.0) over_5ms++;
        if(r.synth_ms > 8.0) over_8ms++;
        if(r.synth_ms > 10.0) over_10ms++;
        if(n_samples < MAX_SAMPLES) {
            v_synth[n_samples] = (float)r.synth_ms;
            v_cpu[n_samples] = (float)r.cpu_ms;
            v_write[n_samples] = (float)r.write_ms;
            v_gap[n_samples] = (float)r.gap_ms;
            n_samples++;
        }
        auto insert_top = [](std::array<Rec, TOP_N> &arr, size_t &n, const Rec &rec,
                             double Rec::*field) {
            if(n < TOP_N) {
                arr[n++] = rec;
            }
            else {
                size_t worst = 0;
                for(size_t i = 1; i < TOP_N; i++) {
                    if(arr[i].*field < arr[worst].*field) worst = i;
                }
                if(rec.*field > arr[worst].*field) arr[worst] = rec;
            }
        };
        insert_top(top, top_n, r, &Rec::synth_ms);
        insert_top(top_write, top_write_n, r, &Rec::write_ms);
        insert_top(top_gap, top_gap_n, r, &Rec::gap_ms);
        if(r.xruns > 0 && xrun_n < XRUN_N) xrun_recs[xrun_n++] = r;
    }

    void print(unsigned rate, snd_pcm_uframes_t period_size, double audio_sec) const
    {
        const double pct = 100.0;
        printf("\n[fluid_rt] profile: periods=%llu samples=%zu audio=%.3f s period_size=%lu (%.3f ms)\n",
               (unsigned long long)periods, n_samples, audio_sec,
               (unsigned long)period_size, 1000.0 * period_size / rate);
        if(periods == 0) return;
        printf("[fluid_rt] profile synth_wall_ms: avg=%.3f p50=%.3f p95=%.3f p99=%.3f max=%.3f "
               "over5ms=%llu(%.3f%%) over8ms=%llu over10ms=%llu\n",
               sum_synth / periods,
               percentile(v_synth, n_samples, 0.50),
               percentile(v_synth, n_samples, 0.95),
               percentile(v_synth, n_samples, 0.99),
               max_synth,
               (unsigned long long)over_5ms, pct * over_5ms / periods,
               (unsigned long long)over_8ms, (unsigned long long)over_10ms);
        printf("[fluid_rt] profile synth_cpu_ms:  avg=%.3f p50=%.3f p95=%.3f p99=%.3f max=%.3f\n",
               sum_cpu / periods,
               percentile(v_cpu, n_samples, 0.50),
               percentile(v_cpu, n_samples, 0.95),
               percentile(v_cpu, n_samples, 0.99),
               max_cpu);
        printf("[fluid_rt] profile write_ms:       avg=%.3f p50=%.3f p95=%.3f p99=%.3f max=%.3f\n",
               sum_write / periods,
               percentile(v_write, n_samples, 0.50),
               percentile(v_write, n_samples, 0.95),
               percentile(v_write, n_samples, 0.99),
               max_write);
        printf("[fluid_rt] profile period_gap_ms:  p50=%.3f p95=%.3f p99=%.3f max=%.3f\n",
               percentile(v_gap, n_samples, 0.50),
               percentile(v_gap, n_samples, 0.95),
               percentile(v_gap, n_samples, 0.99),
               max_gap);
        std::array<Rec, TOP_N> sorted = top;
        size_t tn = top_n;
        std::sort(sorted.begin(), sorted.begin() + tn,
                  [](const Rec &a, const Rec &b) { return a.synth_ms > b.synth_ms; });
        printf("[fluid_rt] profile top %zu slowest synth periods:\n", tn);
        printf("  audio_s   frame     voices  synth_ms  cpu_ms  write_ms  gap_ms  xruns\n");
        for(size_t i = 0; i < tn; i++) {
            const Rec &r = sorted[i];
            printf("  %8.3f  %9llu  %6d  %8.3f  %6.3f  %8.3f  %6.3f  %llu\n",
                   (double)r.frame / rate, (unsigned long long)r.frame, r.voices,
                   r.synth_ms, r.cpu_ms, r.write_ms, r.gap_ms,
                   (unsigned long long)r.xruns);
        }
        auto print_top = [&](const char *title, std::array<Rec, TOP_N> arr, size_t n,
                             double Rec::*field) {
            std::sort(arr.begin(), arr.begin() + n,
                      [field](const Rec &a, const Rec &b) { return a.*field > b.*field; });
            printf("[fluid_rt] profile top %zu slowest %s periods:\n", n, title);
            printf("  audio_s   frame     voices  synth_ms  cpu_ms  write_ms  gap_ms  xruns\n");
            for(size_t i = 0; i < n; i++) {
                const Rec &r = arr[i];
                printf("  %8.3f  %9llu  %6d  %8.3f  %6.3f  %8.3f  %6.3f  %llu\n",
                       (double)r.frame / rate, (unsigned long long)r.frame, r.voices,
                       r.synth_ms, r.cpu_ms, r.write_ms, r.gap_ms,
                       (unsigned long long)r.xruns);
            }
        };
        print_top("write", top_write, top_write_n, &Rec::write_ms);
        print_top("gap", top_gap, top_gap_n, &Rec::gap_ms);
        if(xrun_n > 0) {
            printf("[fluid_rt] profile %zu XRUN periods:\n", xrun_n);
            printf("  audio_s   frame     voices  synth_ms  cpu_ms  write_ms  gap_ms  xruns\n");
            for(size_t i = 0; i < xrun_n; i++) {
                const Rec &r = xrun_recs[i];
                printf("  %8.3f  %9llu  %6d  %8.3f  %6.3f  %8.3f  %6.3f  %llu\n",
                       (double)r.frame / rate, (unsigned long long)r.frame, r.voices,
                       r.synth_ms, r.cpu_ms, r.write_ms, r.gap_ms,
                       (unsigned long long)r.xruns);
            }
        }
        else {
            printf("[fluid_rt] profile: no XRUN periods recorded\n");
        }
    }
};

struct AlsaOut {
    snd_pcm_t *pcm = nullptr;
    unsigned rate = 48000;
    snd_pcm_uframes_t period_size = 64;
    unsigned periods = 2;
    snd_pcm_uframes_t buffer_size = 128;
    snd_pcm_format_t format = SND_PCM_FORMAT_S16_LE;
    unsigned channels = 2;

    bool open(const Options &o)
    {
        int err = snd_pcm_open(&pcm, o.device.c_str(), SND_PCM_STREAM_PLAYBACK, 0);
        if(err < 0) {
            fprintf(stderr, "[fluid_rt] snd_pcm_open(%s) failed: %s\n",
                    o.device.c_str(), snd_strerror(err));
            return false;
        }

        snd_pcm_hw_params_t *hw = nullptr;
        snd_pcm_sw_params_t *sw = nullptr;
        snd_pcm_hw_params_alloca(&hw);
        snd_pcm_sw_params_alloca(&sw);

        if((err = snd_pcm_hw_params_any(pcm, hw)) < 0) goto hw_err;
        if((err = snd_pcm_hw_params_set_access(pcm, hw, SND_PCM_ACCESS_RW_INTERLEAVED)) < 0) goto hw_err;
        if((err = snd_pcm_hw_params_set_format(pcm, hw, format)) < 0) goto hw_err;
        if((err = snd_pcm_hw_params_set_channels(pcm, hw, channels)) < 0) goto hw_err;

        {
            unsigned r = o.rate;
            int dir = 0;
            if((err = snd_pcm_hw_params_set_rate_near(pcm, hw, &r, &dir)) < 0) goto hw_err;
            rate = r;
        }

        {
            snd_pcm_uframes_t p = (snd_pcm_uframes_t)o.period_size;
            int dir = 0;
            if((err = snd_pcm_hw_params_set_period_size_near(pcm, hw, &p, &dir)) < 0) goto hw_err;
            period_size = p;

            unsigned per = o.periods;
            if((err = snd_pcm_hw_params_set_periods_near(pcm, hw, &per, &dir)) < 0) goto hw_err;
            periods = per;
        }

        if((err = snd_pcm_hw_params(pcm, hw)) < 0) goto hw_err;
        {
            int dir = 0;
            snd_pcm_hw_params_get_period_size(hw, &period_size, &dir);
            snd_pcm_hw_params_get_periods(hw, &periods, &dir);
            snd_pcm_hw_params_get_buffer_size(hw, &buffer_size);
            unsigned r = 0;
            snd_pcm_hw_params_get_rate(hw, &r, &dir);
            rate = r;
        }

        if((err = snd_pcm_sw_params_current(pcm, sw)) < 0) goto hw_err;
        /* 先填满整个 buffer 再启动：小 period 下如果只填 1 个 period 就启动，
         * 一次 XRUN 后恢复阶段容易在下一周期再次欠载，形成连续 XRUN 风暴。 */
        if((err = snd_pcm_sw_params_set_start_threshold(pcm, sw, buffer_size)) < 0) goto hw_err;
        if((err = snd_pcm_sw_params_set_avail_min(pcm, sw, period_size)) < 0) goto hw_err;
        if((err = snd_pcm_sw_params(pcm, sw)) < 0) goto hw_err;
        if((err = snd_pcm_prepare(pcm)) < 0) goto hw_err;

        return true;

    hw_err:
        fprintf(stderr, "[fluid_rt] ALSA hw_params failed: %s\n", snd_strerror(err));
        snd_pcm_close(pcm);
        pcm = nullptr;
        return false;
    }

    void close()
    {
        if(pcm) {
            snd_pcm_close(pcm);
            pcm = nullptr;
        }
    }
};

struct AlsaSeqIn {
    snd_seq_t *seq = nullptr;
    int client = -1;
    int port = -1;

    bool open(const Options &o)
    {
        const char *name = o.seq_name.c_str();
        if(snd_seq_open(&seq, "default", SND_SEQ_OPEN_INPUT, SND_SEQ_NONBLOCK) < 0) {
            fprintf(stderr, "[fluid_rt] ALSA sequencer open failed\n");
            seq = nullptr;
            return false;
        }
        snd_seq_set_client_name(seq, name);
        /* Kernel default input pool is 200 cells; maximum is 2000 cells.
         * A single dense SMF tick can deliver >200 events in one audio period
         * (1812_Overture has 245 events in its first 10 ms).  On FIFO overflow
         * the kernel clears the whole FIFO and returns -ENOSPC, losing program
         * changes/CCs and leaving channels on default Grand Piano.  Use the
         * maximum input pool to absorb dense startup/seek bursts. */
        {
            int perr = snd_seq_set_client_pool_input(seq, 2000);
            if(perr < 0) {
                fprintf(stderr, "[fluid_rt] warning: snd_seq_set_client_pool_input failed: %s\n",
                        snd_strerror(perr));
            }
        }
        port = snd_seq_create_simple_port(
            seq, "MIDI IN",
            SND_SEQ_PORT_CAP_WRITE | SND_SEQ_PORT_CAP_SUBS_WRITE,
            SND_SEQ_PORT_TYPE_MIDI_GENERIC | SND_SEQ_PORT_TYPE_APPLICATION);
        if(port < 0) {
            fprintf(stderr, "[fluid_rt] snd_seq_create_simple_port failed\n");
            snd_seq_close(seq);
            seq = nullptr;
            return false;
        }
        client = snd_seq_client_id(seq);
        if(client < 0) {
            fprintf(stderr, "[fluid_rt] snd_seq_client_id failed\n");
            snd_seq_close(seq);
            seq = nullptr;
            return false;
        }
        return true;
    }

    void close()
    {
        if(seq) {
            snd_seq_close(seq);
            seq = nullptr;
        }
    }
};

// MIDI 1.0 NRPN state, per channel (MIDI spec: CC99=NRPN MSB, CC98=NRPN LSB,
// CC6=Data Entry MSB, CC38=Data Entry LSB, CC101/100 select RPN instead,
// CC121 Reset All Controllers clears selection).  Only our reserved master-FX
// block 0x2000..0x200F is intercepted; all CCs still pass through to FluidSynth
// so its SF2 NRPN/RPN sound parameters keep working.
struct NrpnFxState {
    struct ChannelState {
        uint8_t sel_msb = 127;
        uint8_t sel_lsb = 127;
        bool active = false;
        uint8_t data_msb = 0;
        uint8_t data_lsb = 0;
    };
    std::array<ChannelState, 16> channels{};

    static bool is_fx_nrpn(uint16_t nrpn)
    {
        return (nrpn >= 0x2000u && nrpn <= 0x200fu) ||
               (nrpn >= 0x2100u && nrpn <= 0x213bu);
    }

    void reset_channel(int ch)
    {
        channels[ch & 0x0f] = ChannelState{};
    }

    void handle_cc(int ch, int cc, int value, MasterFx &fx, bool log)
    {
        ChannelState &s = channels[ch & 0x0f];
        value &= 0x7f;
        switch(cc) {
        case 0x63: { /* NRPN MSB */
            uint16_t old = (uint16_t)((s.sel_msb << 7) | s.sel_lsb);
            s.sel_msb = (uint8_t)value;
            s.sel_lsb = 0; /* MSB select resets LSB to 0 (common MIDI practice) */
            s.active = true;
            if((((uint16_t)s.sel_msb << 7) | s.sel_lsb) != old) {
                s.data_msb = 0;
                s.data_lsb = 0;
            }
            break;
        }
        case 0x62: { /* NRPN LSB */
            uint16_t old = (uint16_t)((s.sel_msb << 7) | s.sel_lsb);
            s.sel_lsb = (uint8_t)value;
            s.active = true;
            if((((uint16_t)s.sel_msb << 7) | s.sel_lsb) != old) {
                s.data_msb = 0;
                s.data_lsb = 0;
            }
            break;
        }
        case 0x65: /* RPN MSB */
        case 0x64: /* RPN LSB */
            s.active = false;
            break;
        case 0x06: /* Data Entry MSB */
        case 0x26: /* Data Entry LSB (CC38) */ {
            if(cc == 0x06) s.data_msb = (uint8_t)value;
            else s.data_lsb = (uint8_t)value;
            if(s.active) {
                uint16_t nrpn = (uint16_t)((s.sel_msb << 7) | s.sel_lsb);
                if(is_fx_nrpn(nrpn)) {
                    uint16_t data = (uint16_t)((s.data_msb << 7) | s.data_lsb);
                    fx.apply_nrpn(nrpn, data, log);
                }
            }
            break;
        }
        case 0x79: /* Reset All Controllers: clear selection/data state */
            reset_channel(ch);
            break;
        default:
            break;
        }
    }
};

struct PlayerMidiContext {
    fluid_synth_t *synth = nullptr;
    MasterFx *fx = nullptr;
    NrpnFxState *nrpn = nullptr;
    bool nrpn_log = false;
};

int handle_player_midi_event(void *data, fluid_midi_event_t *event)
{
    PlayerMidiContext *ctx = (PlayerMidiContext *)data;
    if(fluid_midi_event_get_type(event) == 0xb0) { /* MIDI CONTROL_CHANGE status */
        int ch = fluid_midi_event_get_channel(event);
        int cc = fluid_midi_event_get_control(event);
        int value = fluid_midi_event_get_value(event);
        ctx->nrpn->handle_cc(ch, cc, value, *ctx->fx, ctx->nrpn_log);
    }
    return fluid_synth_handle_midi_event(ctx->synth, event);
}

void handle_seq_event(fluid_synth_t *synth, MasterFx &fx, NrpnFxState &nrpn,
                      const snd_seq_event_t *ev, uint64_t &event_count, bool nrpn_log)
{
    switch(ev->type) {
    case SND_SEQ_EVENT_NOTEON: {
        int ch = ev->data.note.channel & 0x0f;
        int note = ev->data.note.note & 0x7f;
        int vel = ev->data.note.velocity & 0x7f;
        if(vel == 0) fluid_synth_noteoff(synth, ch, note);
        else fluid_synth_noteon(synth, ch, note, vel);
        event_count++;
        break;
    }
    case SND_SEQ_EVENT_NOTEOFF: {
        int ch = ev->data.note.channel & 0x0f;
        int note = ev->data.note.note & 0x7f;
        fluid_synth_noteoff(synth, ch, note);
        event_count++;
        break;
    }
    case SND_SEQ_EVENT_KEYPRESS: {
        int ch = ev->data.note.channel & 0x0f;
        int note = ev->data.note.note & 0x7f;
        int vel = ev->data.note.velocity & 0x7f;
        fluid_synth_key_pressure(synth, ch, note, vel);
        event_count++;
        break;
    }
    case SND_SEQ_EVENT_CONTROLLER: {
        int ch = ev->data.control.channel & 0x0f;
        int param = (int)ev->data.control.param & 0x3fff;
        int value = ev->data.control.value;
        if(value < 0) value = 0;
        if(param <= 127) nrpn.handle_cc(ch, param, value, fx, nrpn_log);
        fluid_synth_cc(synth, ch, param, value);
        event_count++;
        break;
    }
    case SND_SEQ_EVENT_PGMCHANGE: {
        int ch = ev->data.control.channel & 0x0f;
        int prog = ev->data.control.value & 0x7f;
        fluid_synth_program_change(synth, ch, prog);
        event_count++;
        break;
    }
    case SND_SEQ_EVENT_PITCHBEND: {
        int ch = ev->data.control.channel & 0x0f;
        int val = ev->data.control.value + 8192; /* ALSA: -8192..8191 -> FluidSynth 0..16383 */
        if(val < 0) val = 0;
        if(val > 16383) val = 16383;
        fluid_synth_pitch_bend(synth, ch, val);
        event_count++;
        break;
    }
    case SND_SEQ_EVENT_CHANPRESS: {
        int ch = ev->data.control.channel & 0x0f;
        int val = ev->data.control.value & 0x7f;
        fluid_synth_channel_pressure(synth, ch, val);
        event_count++;
        break;
    }
    case SND_SEQ_EVENT_SYSEX: {
        if(ev->data.ext.ptr && ev->data.ext.len > 0) {
            const unsigned char *data = (const unsigned char *)ev->data.ext.ptr;
            int len = (int)ev->data.ext.len;
            /* ALSA sequencer variable-length SYSEX includes F0/F7;
             * FluidSynth's fluid_synth_sysex() expects the payload without
             * them (same convention as FluidSynth's own ALSA MIDI driver). */
            if(len > 0 && data[0] == 0xF0) {
                data++;
                len--;
            }
            if(len > 0 && data[len - 1] == 0xF7) {
                len--;
            }
            if(len > 0) {
                fluid_synth_sysex(synth,
                                  (const char *)data,
                                  len,
                                  nullptr, nullptr, nullptr, 0);
            }
            event_count++;
        }
        break;
    }
    default:
        break;
    }
}

void drain_seq_events(snd_seq_t *seq, fluid_synth_t *synth,
                      MasterFx &fx, NrpnFxState &nrpn,
                      uint64_t &event_count, uint64_t &overflow_count,
                      bool nrpn_log)
{
    if(!seq) return;
    for(;;) {
        snd_seq_event_t *ev = nullptr;
        int r = snd_seq_event_input(seq, &ev);
        if(r == -ENOSPC) {
            /* Kernel cleared the input FIFO after an overflow; keep draining
             * any events that arrive after the reset instead of stopping. */
            overflow_count++;
            continue;
        }
        if(r < 0) break; /* -EAGAIN when queue empty */
        if(!ev) continue;
        handle_seq_event(synth, fx, nrpn, ev, event_count, nrpn_log);
    }
}

bool write_period(AlsaOut &out, const int16_t *buf, snd_pcm_uframes_t frames,
                  uint64_t &xruns, bool &fatal)
{
    snd_pcm_uframes_t off = 0;
    while(off < frames) {
        snd_pcm_sframes_t n = snd_pcm_writei(out.pcm, buf + off * 2, frames - off);
        if(n < 0) {
            if(n == -EAGAIN) continue;
            if(n == -EINTR) {
                if(g_stop) return false;
                continue;
            }
            xruns++;
            int err = snd_pcm_recover(out.pcm, (int)n, 1);
            if(err < 0) {
                fprintf(stderr, "[fluid_rt] snd_pcm_recover failed: %s\n", snd_strerror(err));
                fatal = true;
                return false;
            }
            continue;
        }
        if(n == 0) {
            fatal = true;
            return false;
        }
        off += (snd_pcm_uframes_t)n;
    }
    return true;
}

void pin_aux_threads_to_cpu(int cpu)
{
    const pid_t self = (pid_t)syscall(SYS_gettid);
    DIR *dir = opendir("/proc/self/task");
    if(!dir) {
        fprintf(stderr, "[fluid_rt] warning: open /proc/self/task failed: %s\n",
                strerror(errno));
        return;
    }
    cpu_set_t set;
    CPU_ZERO(&set);
    CPU_SET(cpu, &set);
    int pinned = 0;
    struct dirent *de;
    while((de = readdir(dir)) != nullptr) {
        if(de->d_name[0] < '0' || de->d_name[0] > '9') continue;
        pid_t tid = (pid_t)atoi(de->d_name);
        if(tid == self) continue;
        if(sched_setaffinity(tid, sizeof(set), &set) != 0) {
            fprintf(stderr, "[fluid_rt] warning: pin tid %d to CPU%d failed: %s\n",
                    (int)tid, cpu, strerror(errno));
            continue;
        }
        char comm[32] = "?";
        char path[64];
        snprintf(path, sizeof(path), "/proc/self/task/%d/comm", (int)tid);
        FILE *f = fopen(path, "r");
        if(f) {
            if(fgets(comm, sizeof(comm), f)) {
                size_t l = strlen(comm);
                while(l > 0 && (comm[l - 1] == '\n' || comm[l - 1] == '\r')) comm[--l] = '\0';
            }
            fclose(f);
        }
        printf("[fluid_rt] pinned aux thread tid=%d (%s) -> CPU%d\n",
               (int)tid, comm, cpu);
        pinned++;
    }
    closedir(dir);
    if(pinned == 0) {
        printf("[fluid_rt] note: no aux threads found to pin to CPU%d\n", cpu);
    }
}

void print_affinity_and_sched(int cpu)
{
    cpu_set_t set;
    CPU_ZERO(&set);
    if(sched_getaffinity(0, sizeof(set), &set) == 0) {
        printf("[fluid_rt] affinity:" );
        for(int i = 0; i < CPU_SETSIZE; i++) {
            if(CPU_ISSET(i, &set)) printf(" %d", i);
        }
        printf("\n");
    }
    int policy = sched_getscheduler(0);
    struct sched_param sp;
    memset(&sp, 0, sizeof(sp));
    sched_getparam(0, &sp);
    printf("[fluid_rt] scheduler=%s priority=%d (requested cpu=%d)\n",
           policy == SCHED_FIFO ? "SCHED_FIFO" :
           policy == SCHED_RR ? "SCHED_RR" :
           policy == SCHED_OTHER ? "SCHED_OTHER" : "other",
           sp.sched_priority, cpu);
}

class VirtualInTap
{
public:
    struct Stats {
        uint64_t written_blocks = 0;
        uint64_t ring_drops = 0;
        uint64_t pcm_xruns = 0;
        uint64_t pcm_errors = 0;
    };

    VirtualInTap() = default;
    VirtualInTap(const VirtualInTap &) = delete;
    VirtualInTap &operator=(const VirtualInTap &) = delete;
    ~VirtualInTap() { stop(); }

    bool init(const std::string &device, unsigned rate, size_t period_frames, int cpu)
    {
        device_ = device;
        rate_ = rate;
        period_frames_ = period_frames;
        block_samples_ = period_frames_ * 2;
        block_bytes_ = block_samples_ * sizeof(int16_t);
        cpu_ = cpu;
        if(block_samples_ == 0 || block_bytes_ == 0) return false;

        size_t target_bytes = 4u * 1024u * 1024u;
        uint32_t blocks = (uint32_t)(target_bytes / block_bytes_);
        if(blocks < 256u) blocks = 256u;
        uint32_t cap = 1u;
        while(cap < blocks) cap <<= 1;
        capacity_ = cap;
        ring_.assign((size_t)capacity_ * block_samples_, 0);
        stage_.assign(block_samples_, 0);

        int err = snd_pcm_open(&pcm_, device_.c_str(), SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK);
        if(err < 0) {
            fprintf(stderr, "[fluid_rt] warning: virtual-in open %s failed: %s\n",
                    device_.c_str(), snd_strerror(err));
            pcm_ = nullptr;
            return false;
        }

        snd_pcm_hw_params_t *hw = nullptr;
        snd_pcm_hw_params_alloca(&hw);
        if((err = snd_pcm_hw_params_any(pcm_, hw)) < 0 ||
           (err = snd_pcm_hw_params_set_access(pcm_, hw, SND_PCM_ACCESS_RW_INTERLEAVED)) < 0 ||
           (err = snd_pcm_hw_params_set_format(pcm_, hw, SND_PCM_FORMAT_S16_LE)) < 0 ||
           (err = snd_pcm_hw_params_set_channels(pcm_, hw, 2)) < 0) {
            fprintf(stderr, "[fluid_rt] warning: virtual-in hw params setup failed: %s\n",
                    snd_strerror(err));
            snd_pcm_close(pcm_);
            pcm_ = nullptr;
            return false;
        }
        unsigned actual_rate = rate_;
        err = snd_pcm_hw_params_set_rate_near(pcm_, hw, &actual_rate, nullptr);
        if(err < 0 || actual_rate != rate_) {
            fprintf(stderr, "[fluid_rt] warning: virtual-in rate %u unsupported (got %u): %s\n",
                    rate_, actual_rate, err < 0 ? snd_strerror(err) : "mismatch");
            snd_pcm_close(pcm_);
            pcm_ = nullptr;
            return false;
        }
        snd_pcm_uframes_t actual_period = (snd_pcm_uframes_t)period_frames_;
        err = snd_pcm_hw_params_set_period_size_near(pcm_, hw, &actual_period, nullptr);
        if(err < 0) {
            fprintf(stderr, "[fluid_rt] warning: virtual-in period size setup failed: %s\n",
                    snd_strerror(err));
            snd_pcm_close(pcm_);
            pcm_ = nullptr;
            return false;
        }
        unsigned actual_periods = 4;
        err = snd_pcm_hw_params_set_periods_near(pcm_, hw, &actual_periods, nullptr);
        if(err < 0) {
            fprintf(stderr, "[fluid_rt] warning: virtual-in periods setup failed: %s\n",
                    snd_strerror(err));
            snd_pcm_close(pcm_);
            pcm_ = nullptr;
            return false;
        }
        if((err = snd_pcm_hw_params(pcm_, hw)) < 0) {
            fprintf(stderr, "[fluid_rt] warning: virtual-in hw_params failed: %s\n",
                    snd_strerror(err));
            snd_pcm_close(pcm_);
            pcm_ = nullptr;
            return false;
        }

        FILE *probe = fopen("/proc/asound/Loopback/pcm1c/sub0/status", "r");
        if(probe) {
            fclose(probe);
            has_status_ = true;
        } else {
            fprintf(stderr, "[fluid_rt] warning: virtual-in capture status /proc/asound/Loopback/pcm1c/sub0/status unavailable; feeding bridge continuously\n");
        }

        initialized_ = true;
        active_.store(true, std::memory_order_relaxed);
        printf("[fluid_rt] virtual-in: %s rate=%u period=%zu blocks=%u (%.1f s, bridge CPU%d); capture=hw:Loopback,1,0\n",
               device_.c_str(), rate_, period_frames_, capacity_,
               (double)capacity_ * (double)period_frames_ / (double)rate_, cpu_);
        fflush(stdout);
        return true;
    }

    bool start()
    {
        if(!initialized_) return false;
        stop_.store(false, std::memory_order_release);
        int err = pthread_create(&thread_, nullptr, &VirtualInTap::thread_entry, this);
        if(err != 0) {
            fprintf(stderr, "[fluid_rt] warning: virtual-in bridge pthread_create failed: %s\n",
                    strerror(err));
            active_.store(false, std::memory_order_release);
            return false;
        }
        started_ = true;
        return true;
    }

    void stop()
    {
        stop_.store(true, std::memory_order_release);
        if(started_) {
            pthread_join(thread_, nullptr);
            started_ = false;
        }
        active_.store(false, std::memory_order_release);
        if(pcm_) {
            snd_pcm_drop(pcm_);
            snd_pcm_close(pcm_);
            pcm_ = nullptr;
        }
    }

    bool initialized() const { return initialized_; }
    const std::string &device() const { return device_; }

    Stats stats() const
    {
        Stats s;
        s.written_blocks = written_blocks_.load(std::memory_order_relaxed);
        s.ring_drops = drops_.load(std::memory_order_relaxed);
        s.pcm_xruns = pcm_xruns_.load(std::memory_order_relaxed);
        s.pcm_errors = pcm_errors_.load(std::memory_order_relaxed);
        return s;
    }

    // Called in the CPU0 RT render loop: fixed-size memcpy + lock-free ring ops,
    // no allocation, no syscalls, no blocking.
    void push(const int16_t *buf)
    {
        if(!active_.load(std::memory_order_relaxed)) return;
        uint32_t h = head_.load(std::memory_order_relaxed);
        uint32_t t = tail_.load(std::memory_order_acquire);
        if((uint32_t)(h - t) >= capacity_) {
            drops_.fetch_add(1, std::memory_order_relaxed);
            return;
        }
        int16_t *slot = ring_.data() + (size_t)(h & (capacity_ - 1u)) * block_samples_;
        memcpy(slot, buf, block_bytes_);
        head_.store(h + 1u, std::memory_order_release);
    }

private:
    static void *thread_entry(void *arg)
    {
        static_cast<VirtualInTap *>(arg)->thread_main();
        return nullptr;
    }

    static void sleep_ms(int ms)
    {
        struct timespec ts;
        ts.tv_sec = ms / 1000;
        ts.tv_nsec = (long)(ms % 1000) * 1000000L;
        nanosleep(&ts, nullptr);
    }

    bool pop(int16_t *dst)
    {
        uint32_t t = tail_.load(std::memory_order_relaxed);
        uint32_t h = head_.load(std::memory_order_acquire);
        if(t == h) return false;
        const int16_t *slot = ring_.data() + (size_t)(t & (capacity_ - 1u)) * block_samples_;
        memcpy(dst, slot, block_bytes_);
        tail_.store(t + 1u, std::memory_order_release);
        return true;
    }

    void discard_ring()
    {
        uint32_t h = head_.load(std::memory_order_acquire);
        tail_.store(h, std::memory_order_release);
    }

    bool capture_is_open()
    {
        if(!has_status_) return true; /* no proc status: feeding continuously */
        FILE *fp = fopen("/proc/asound/Loopback/pcm1c/sub0/status", "r");
        if(!fp) return false;
        char line[128];
        bool open = false;
        while(fgets(line, sizeof(line), fp)) {
            if(strncmp(line, "state:", 6) == 0) {
                open = true;
                break;
            }
        }
        fclose(fp);
        return open;
    }

    void thread_main()
    {
        if(cpu_ >= 0 && cpu_ < CPU_SETSIZE) {
            cpu_set_t set;
            CPU_ZERO(&set);
            CPU_SET(cpu_, &set);
            pthread_setaffinity_np(pthread_self(), sizeof(set), &set);
        }
        prctl(PR_SET_NAME, "vloop-in", 0, 0, 0);

        bool capture_was_open = false;
        bool have_block = false;
        size_t offset = 0;
        bool capture_open = false;
        double last_status_check = 0.0;

        while(!stop_.load(std::memory_order_acquire)) {
            double now = now_mono_sec();
            if(last_status_check == 0.0 || now - last_status_check >= 0.02) {
                capture_open = capture_is_open();
                last_status_check = now;
            }

            if(!capture_open) {
                discard_ring();
                have_block = false;
                offset = 0;
                if(capture_was_open && pcm_) {
                    snd_pcm_drop(pcm_);
                    capture_was_open = false;
                }
                sleep_ms(2);
                continue;
            }

            if(!capture_was_open && pcm_) {
                int pr = snd_pcm_prepare(pcm_);
                if(pr < 0) {
                    pcm_errors_.fetch_add(1, std::memory_order_relaxed);
                    sleep_ms(5);
                    continue;
                }
                capture_was_open = true;
            }

            if(!have_block) {
                if(!pop(stage_.data())) {
                    sleep_ms(1);
                    continue;
                }
                have_block = true;
                offset = 0;
            }

            snd_pcm_sframes_t n = snd_pcm_writei(
                pcm_, stage_.data() + offset * 2,
                (snd_pcm_uframes_t)(period_frames_ - offset));
            if(n > 0) {
                offset += (size_t)n;
                if(offset >= period_frames_) {
                    have_block = false;
                    offset = 0;
                    written_blocks_.fetch_add(1, std::memory_order_relaxed);
                }
                continue;
            }
            if(n == -EAGAIN) {
                snd_pcm_wait(pcm_, 20);
                continue;
            }
            if(n == -EPIPE || n == -ESTRPIPE) {
                pcm_xruns_.fetch_add(1, std::memory_order_relaxed);
                int rec = snd_pcm_recover(pcm_, (int)n, 1);
                if(rec < 0) pcm_errors_.fetch_add(1, std::memory_order_relaxed);
                last_status_check = 0.0; /* re-check capture open/closed promptly */
                sleep_ms(5);
                continue;
            }
            if(n < 0) {
                uint64_t e = pcm_errors_.fetch_add(1, std::memory_order_relaxed) + 1;
                if(e == 1) {
                    fprintf(stderr, "[fluid_rt] warning: virtual-in write failed: %s\n",
                            snd_strerror((int)n));
                }
                int rec = snd_pcm_recover(pcm_, (int)n, 1);
                if(rec < 0) sleep_ms(5);
                continue;
            }
        }
    }

    std::string device_;
    unsigned rate_ = 48000;
    size_t period_frames_ = 0;
    size_t block_samples_ = 0;
    size_t block_bytes_ = 0;
    int cpu_ = 2;
    uint32_t capacity_ = 0;

    std::vector<int16_t> ring_;
    std::vector<int16_t> stage_;
    alignas(64) std::atomic<uint32_t> head_{0};
    alignas(64) std::atomic<uint32_t> tail_{0};
    alignas(64) std::atomic<uint64_t> drops_{0};
    alignas(64) std::atomic<uint64_t> written_blocks_{0};
    alignas(64) std::atomic<uint64_t> pcm_xruns_{0};
    alignas(64) std::atomic<uint64_t> pcm_errors_{0};
    alignas(64) std::atomic<bool> active_{false};
    std::atomic<bool> stop_{false};

    snd_pcm_t *pcm_ = nullptr;
    bool has_status_ = false;
    pthread_t thread_{};
    bool started_ = false;
    bool initialized_ = false;
};

} // namespace

int main(int argc, char **argv)
{
    Options opt;
    if(!parse_options(argc, argv, opt)) return 2;

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGHUP, on_signal);

    printf("[fluid_rt] FluidSynth %s\n", fluid_version_str());
    printf("[fluid_rt] sf2=%s\n", opt.sf2.c_str());
    printf("[fluid_rt] pcm=%s rate=%u period=%d periods=%u cpu=%d prio=%d synth_cores=%d worker_cpu=%d polyphony=%d\n",
           opt.device.c_str(), opt.rate, opt.period_size, opt.periods,
           opt.cpu, opt.rt_prio, opt.synth_cores, opt.worker_cpu, opt.polyphony);

    // 先打开 ALSA PCM，取得硬件实际接受的 rate/period/buffer，再按实际 rate 建 synth。
    AlsaOut out;
    if(!out.open(opt)) return 3;
    opt.rate = out.rate;

    printf("[fluid_rt] ALSA hw: rate=%u period_size=%lu periods=%u buffer=%lu frames "
           "(period=%.3f ms, buffer=%.3f ms)\n",
           out.rate, (unsigned long)out.period_size, out.periods,
           (unsigned long)out.buffer_size,
           1000.0 * out.period_size / out.rate,
           1000.0 * out.buffer_size / out.rate);
    if(out.period_size % 64 != 0) {
        printf("[fluid_rt] note: FluidSynth internal render block is 64 frames; "
               "period_size %lu is not a multiple of 64\n",
               (unsigned long)out.period_size);
    }

    MasterFx master_fx;
    NrpnFxState nrpn_fx;
    master_fx.configure(out.rate, opt);
    int eq_band_count = 0;
    for(int i = 0; i < kEqMaxBands; i++) {
        if(master_fx.params.eq_bands[i].enabled) eq_band_count++;
    }
    printf("[fluid_rt] master fx: eq=%s low=%.1fdB@%.0fHz mid=%.1fdB@%.0fHz(Q=%.2f) "
           "high=%.1fdB@%.0fHz bands=%d/%d | comp=%s threshold=%.1fdBFS ratio=%.2f "
           "attack=%.1fms release=%.1fms knee=%.1fdB makeup=%.1fdB | master=%.2fdB\n",
           master_fx.eq_active ? "on" : "bypass",
           master_fx.params.eq_bands[0].gain_db, master_fx.params.eq_bands[0].freq,
           master_fx.params.eq_bands[1].gain_db, master_fx.params.eq_bands[1].freq,
           master_fx.params.eq_bands[1].q, master_fx.params.eq_bands[2].gain_db,
           master_fx.params.eq_bands[2].freq, eq_band_count, kEqMaxBands,
           master_fx.comp_active ? "on" : "bypass",
           master_fx.params.comp_threshold_db, master_fx.params.comp_ratio,
           master_fx.params.comp_attack_ms, master_fx.params.comp_release_ms,
           master_fx.params.comp_knee_db, master_fx.params.comp_makeup_db,
           master_fx.params.master_vol_db);

    // ---- FluidSynth core ----
    fluid_settings_t *settings = new_fluid_settings();
    if(!settings) {
        fprintf(stderr, "[fluid_rt] new_fluid_settings failed\n");
        out.close();
        return 4;
    }
    fluid_settings_setnum(settings, "synth.sample-rate", (double)out.rate);
    fluid_settings_setint(settings, "synth.cpu-cores", opt.synth_cores);
    if(opt.synth_cores > 1) {
        int worker_prio = opt.rt_prio > 10 ? opt.rt_prio - 10 : opt.rt_prio;
        fluid_settings_setint(settings, "audio.realtime-prio", worker_prio);
    }
    fluid_settings_setint(settings, "synth.dynamic-sample-loading", 0); // 预加载全部 sample
    fluid_settings_setnum(settings, "synth.gain", opt.gain);
    fluid_settings_setint(settings, "synth.polyphony", opt.polyphony);
    fluid_settings_setint(settings, "synth.reverb.active", opt.reverb ? 1 : 0);
    fluid_settings_setint(settings, "synth.chorus.active", opt.chorus ? 1 : 0);
    fluid_settings_setstr(settings, "player.timing-source", "sample");

    fluid_synth_t *synth = new_fluid_synth(settings);
    if(!synth) {
        fprintf(stderr, "[fluid_rt] new_fluid_synth failed\n");
        delete_fluid_settings(settings);
        out.close();
        return 5;
    }
    master_fx.attach_synth(synth, opt.gain);
    if(opt.synth_cores > 1) {
        pin_aux_threads_to_cpu(opt.worker_cpu);
    }

    double t_load0 = now_mono_sec();
    int sfont_id = fluid_synth_sfload(synth, opt.sf2.c_str(), 1);
    if(sfont_id == FLUID_FAILED) {
        fprintf(stderr, "[fluid_rt] failed to load SoundFont: %s\n", opt.sf2.c_str());
        delete_fluid_synth(synth);
        delete_fluid_settings(settings);
        out.close();
        return 6;
    }
    double t_load = now_mono_sec() - t_load0;
    printf("[fluid_rt] loaded SoundFont id=%d in %.2f s\n", sfont_id, t_load);

    // ---- MIDI file player（sample 时钟；由 fluid_synth_write_s16 驱动，无额外线程）----
    fluid_player_t *player = nullptr;
    PlayerMidiContext player_midi_ctx;
    player_midi_ctx.synth = synth;
    player_midi_ctx.fx = &master_fx;
    player_midi_ctx.nrpn = &nrpn_fx;
    player_midi_ctx.nrpn_log = opt.nrpn_log;
    if(!opt.midi_file.empty()) {
        player = new_fluid_player(synth);
        if(!player) {
            fprintf(stderr, "[fluid_rt] new_fluid_player failed\n");
            delete_fluid_synth(synth);
            delete_fluid_settings(settings);
            out.close();
            return 7;
        }
        int r = fluid_player_add(player, opt.midi_file.c_str());
        if(r != FLUID_OK) {
            fprintf(stderr, "[fluid_rt] fluid_player_add(%s) failed: %d\n",
                    opt.midi_file.c_str(), r);
            delete_fluid_player(player);
            delete_fluid_synth(synth);
            delete_fluid_settings(settings);
            out.close();
            return 8;
        }
        r = fluid_player_set_playback_callback(player, handle_player_midi_event, &player_midi_ctx);
        if(r != FLUID_OK) {
            fprintf(stderr, "[fluid_rt] fluid_player_set_playback_callback failed: %d\n", r);
            delete_fluid_player(player);
            delete_fluid_synth(synth);
            delete_fluid_settings(settings);
            out.close();
            return 8;
        }
        r = fluid_player_play(player);
        if(r != FLUID_OK) {
            fprintf(stderr, "[fluid_rt] fluid_player_play failed: %d\n", r);
            delete_fluid_player(player);
            delete_fluid_synth(synth);
            delete_fluid_settings(settings);
            out.close();
            return 9;
        }
        printf("[fluid_rt] playing MIDI file=%s\n", opt.midi_file.c_str());
    }

    // ---- 音频缓冲与 RT 设置 ----
    const size_t period_frames = (size_t)out.period_size;
    std::vector<int16_t> audio(period_frames * 2);
    // 预触发一次页面，避免循环内首次写缓冲 page fault。
    memset(audio.data(), 0, audio.size() * sizeof(int16_t));

    VirtualInTap virtual_in;
    if(!opt.virtual_in.empty()) {
        if(!virtual_in.init(opt.virtual_in, out.rate, period_frames, opt.virtual_in_cpu)) {
            fprintf(stderr, "[fluid_rt] warning: virtual-in disabled; continuing without it\n");
        }
    }

    struct rlimit rl;
    rl.rlim_cur = RLIM_INFINITY;
    rl.rlim_max = RLIM_INFINITY;
    if(setrlimit(RLIMIT_MEMLOCK, &rl) != 0) {
        fprintf(stderr, "[fluid_rt] warning: setrlimit(RLIMIT_MEMLOCK) failed: %s\n",
                strerror(errno));
    }
    if(mlockall(MCL_CURRENT | MCL_FUTURE) != 0) {
        fprintf(stderr, "[fluid_rt] warning: mlockall failed: %s\n", strerror(errno));
    }
    else {
        printf("[fluid_rt] mlockall(MCL_CURRENT|MCL_FUTURE) ok\n");
    }

    if(virtual_in.initialized()) {
        if(!virtual_in.start()) {
            fprintf(stderr, "[fluid_rt] warning: virtual-in bridge thread not started\n");
        }
    }

    cpu_set_t cpuset;
    CPU_ZERO(&cpuset);
    CPU_SET(opt.cpu, &cpuset);
    if(sched_setaffinity(0, sizeof(cpuset), &cpuset) != 0) {
        fprintf(stderr, "[fluid_rt] warning: sched_setaffinity(%d) failed: %s\n",
                opt.cpu, strerror(errno));
    }
    if(opt.rt_prio > 0) {
        struct sched_param sp;
        memset(&sp, 0, sizeof(sp));
        sp.sched_priority = opt.rt_prio;
        if(sched_setscheduler(0, SCHED_FIFO, &sp) != 0) {
            fprintf(stderr, "[fluid_rt] warning: SCHED_FIFO prio=%d failed: %s\n",
                    opt.rt_prio, strerror(errno));
        }
    }
    prctl(PR_SET_NAME, "fluid-rt", 0, 0, 0);
    print_affinity_and_sched(opt.cpu);

    // ---- ALSA sequencer 输入（可选；放到 RT 就绪之后，日志出现即表示可发送）----
    AlsaSeqIn seq;
    if(opt.enable_seq) {
        if(seq.open(opt)) {
            printf("[fluid_rt] ALSA sequencer input port=%d:%d (%s)\n",
                   seq.client, seq.port, opt.seq_name.c_str());
            printf("[fluid_rt] send live MIDI: aplaymidi -p %d:%d FILE.mid\n",
                   seq.client, seq.port);
            fflush(stdout);
        }
        else {
            printf("[fluid_rt] warning: ALSA sequencer input unavailable; continuing\n");
        }
    }

    // ---- 主渲染/播放循环 ----
    const bool stop_after_player = (!opt.midi_file.empty() && opt.seconds <= 0.0);
    uint64_t target_frames = 0;
    if(opt.seconds > 0.0) {
        target_frames = (uint64_t)std::llround(opt.seconds * (double)out.rate);
    }

    uint64_t frames_written = 0;
    uint64_t xruns = 0;
    uint64_t seq_events = 0;
    uint64_t seq_overflows = 0;
    uint64_t synth_errors = 0;
    int peak = 0;
    int quiet_blocks = 0;
    bool fatal = false;
    ProfileStats prof;
    if(opt.profile) prof.init();
    double prev_period_start = 0.0;
    const float period_ms = 1000.0f * (float)out.period_size / (float)out.rate;
    const double t0 = now_mono_sec();
    const double c0 = now_cpu_sec();

    while(!g_stop) {
        if(target_frames != 0 && frames_written >= target_frames) break;

        if(player && stop_after_player) {
            int status = fluid_player_get_status(player);
            if(status == FLUID_PLAYER_DONE &&
               fluid_synth_get_active_voice_count(synth) == 0) {
                if(++quiet_blocks > 16) break;
            }
            else {
                quiet_blocks = 0;
            }
        }

        drain_seq_events(seq.seq, synth, master_fx, nrpn_fx,
                         seq_events, seq_overflows, opt.nrpn_log);
        /* Apply live-seq FX/master-gain changes before this period's synth
         * render (player-file NRPNs are picked up again just after render). */
        master_fx.apply_pending();
        master_fx.advance_master_gain(period_ms);

        double p_start = 0.0, p_cpu0 = 0.0;
        int period_voices = 0;
        uint64_t period_frame = frames_written;
        uint64_t period_xruns0 = xruns;
        if(opt.profile) {
            p_start = now_mono_sec();
            p_cpu0 = now_thread_cpu_sec();
            period_voices = fluid_synth_get_active_voice_count(synth);
        }

        int r = fluid_synth_write_s16(synth, (int)period_frames,
                                      audio.data(), 0, 2,
                                      audio.data(), 1, 2);
        if(r != FLUID_OK) {
            synth_errors++;
            if(synth_errors > 10) break;
        }
        /* Coalesce all NRPN/player FX changes from this period and rebuild
         * coefficients once, just before the master FX pass. */
        master_fx.apply_pending();
        master_fx.process(audio.data(), period_frames);
        virtual_in.push(audio.data());

        double p_mid = 0.0, p_cpu1 = 0.0;
        if(opt.profile) {
            p_cpu1 = now_thread_cpu_sec();
            p_mid = now_mono_sec();
        }

        for(size_t i = 0; i < period_frames * 2; i++) {
            int v = audio[i];
            if(v < 0) v = -v;
            if(v > peak) peak = v;
        }
        bool wrote_ok = write_period(out, audio.data(), out.period_size, xruns, fatal);
        if(opt.profile) {
            const double p_end = now_mono_sec();
            ProfileStats::Rec rec;
            rec.frame = period_frame;
            rec.voices = period_voices;
            rec.synth_ms = (p_mid - p_start) * 1000.0;
            rec.cpu_ms = (p_cpu1 - p_cpu0) * 1000.0;
            rec.write_ms = (p_end - p_mid) * 1000.0;
            rec.gap_ms = prev_period_start > 0.0 ? (p_start - prev_period_start) * 1000.0 : 0.0;
            rec.xruns = xruns - period_xruns0;
            prev_period_start = p_start;
            prof.add(rec);
        }
        if(!wrote_ok) break;
        frames_written += period_frames;
    }

    const double wall = now_mono_sec() - t0;
    const double cpu = now_cpu_sec() - c0;
    virtual_in.stop();
    const VirtualInTap::Stats virtual_in_stats = virtual_in.stats();

    const double audio_sec = (double)frames_written / out.rate;
    printf("\n[fluid_rt] done: frames=%llu (audio=%.3f s, wall=%.3f s, realtime=%.3fx)\n",
           (unsigned long long)frames_written,
           audio_sec,
           wall,
           wall > 0.0 ? audio_sec / wall : 0.0);
    printf("[fluid_rt] stats: xruns=%llu synth_errors=%llu seq_events=%llu seq_overflows=%llu "
           "peak=%d/32767 cpu=%.1f%% (cpu=%.3fs / wall=%.3fs)\n",
           (unsigned long long)xruns,
           (unsigned long long)synth_errors,
           (unsigned long long)seq_events,
           (unsigned long long)seq_overflows,
           peak,
           wall > 0.0 ? cpu / wall * 100.0 : 0.0,
           cpu, wall);
    if(virtual_in.initialized()) {
        printf("[fluid_rt] virtual-in: device=%s written_blocks=%llu ring_drops=%llu pcm_xruns=%llu pcm_errors=%llu\n",
               virtual_in.device().c_str(),
               (unsigned long long)virtual_in_stats.written_blocks,
               (unsigned long long)virtual_in_stats.ring_drops,
               (unsigned long long)virtual_in_stats.pcm_xruns,
               (unsigned long long)virtual_in_stats.pcm_errors);
    }
    printf("[fluid_rt] configured latency: buffer=%.3f ms (period=%.3f ms, period_size=%lu, periods=%u)\n",
           1000.0 * out.buffer_size / out.rate,
           1000.0 * out.period_size / out.rate,
           (unsigned long)out.period_size, out.periods);

    if(opt.profile) {
        prof.print(out.rate, out.period_size, audio_sec);
    }

    // ---- 清理（先停止音频/播放器，再释放 FluidSynth）----
    if(player) {
        fluid_player_stop(player);
        delete_fluid_player(player);
    }
    delete_fluid_synth(synth);
    delete_fluid_settings(settings);
    seq.close();
    out.close();

    return fatal ? 10 : 0;
}
