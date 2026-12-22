/* FluidSynth - A Software Synthesizer
 *
 * Copyright (C) 2003  Peter Hanappe and others.
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public License
 * as published by the Free Software Foundation; either version 2.1 of
 * the License, or (at your option) any later version.
 *
 * This library is distributed in the hope that it will be useful, but
 * WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
 * Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with this library; if not, write to the Free
 * Software Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA
 * 02110-1301, USA
 */

#include "fluid_conv.h"
#include "fluid_sys.h"
#include "fluid_conv_tables.inc.h"

/*
 * Fast 2^x for Cortex-A7 (VFPv4/NEON).
 *
 * The ARMv7 hard-float features (vfpv4 + neon) provide add/mul/div/sqrt and
 * conversions, but no transcendental instruction.  powf()/exp2() are thus
 * software libm calls; the compiler even lowered powf(2, x) to double exp2().
 * fluid_tc2sec() is called ~10-12 times per note-on (envelope delay/attack/
 * hold/decay/release), so replace it with IEEE-754 exponent construction plus
 * a small linear-interpolated 2^(i/128) lookup table:
 *   2^x = 2^floor(x) * 2^frac(x)
 * exponent bits are built directly as ((n + 127) << 23), mantissa from table.
 * Relative error from linear interpolation is < 4e-6 (inaudible for timecents).
 */
#define FLUID_POW2_TAB_BITS 7
#define FLUID_POW2_TAB_SIZE (1 << FLUID_POW2_TAB_BITS)
#define FLUID_LOG2_10 3.32192809488736234787f

static const fluid_real_t fluid_pow2_frac_tab[FLUID_POW2_TAB_SIZE + 1] =
{
    1.0f, 1.0054299f, 1.01088929f, 1.01637831f, 1.02189715f, 1.02744595f, 1.03302488f, 1.0386341f,
    1.04427378f, 1.04994409f, 1.05564518f, 1.06137723f, 1.0671404f, 1.07293487f, 1.0787608f, 1.08461836f,
    1.09050773f, 1.09642908f, 1.10238258f, 1.10836841f, 1.11438674f, 1.12043775f, 1.12652162f, 1.13263852f,
    1.13878863f, 1.14497214f, 1.15118923f, 1.15744007f, 1.16372486f, 1.17004377f, 1.17639699f, 1.18278471f,
    1.18920712f, 1.19566439f, 1.20215673f, 1.20868432f, 1.21524736f, 1.22184603f, 1.22848054f, 1.23515106f,
    1.24185781f, 1.24860098f, 1.25538076f, 1.26219735f, 1.26905096f, 1.27594178f, 1.28287002f, 1.28983587f,
    1.29683955f, 1.30388127f, 1.31096121f, 1.3180796f, 1.32523664f, 1.33243255f, 1.33966752f, 1.34694179f,
    1.35425555f, 1.36160902f, 1.36900242f, 1.37643597f, 1.38390988f, 1.39142438f, 1.39897967f, 1.40657599f,
    1.41421356f, 1.4218926f, 1.42961334f, 1.437376f, 1.44518081f, 1.453028f, 1.46091779f, 1.46885043f,
    1.47682615f, 1.48484517f, 1.49290773f, 1.50101407f, 1.50916443f, 1.51735904f, 1.52559815f, 1.533882f,
    1.54221083f, 1.55058488f, 1.5590044f, 1.56746964f, 1.57598085f, 1.58453827f, 1.59314215f, 1.60179276f,
    1.61049033f, 1.61923514f, 1.62802742f, 1.63686745f, 1.64575548f, 1.65469177f, 1.66367658f, 1.67271018f,
    1.68179283f, 1.6909248f, 1.70010635f, 1.70933776f, 1.7186193f, 1.72795123f, 1.73733384f, 1.74676739f,
    1.75625216f, 1.76578844f, 1.77537649f, 1.78501661f, 1.79470908f, 1.80445417f, 1.81425218f, 1.82410339f,
    1.83400809f, 1.84396657f, 1.85397913f, 1.86404605f, 1.87416763f, 1.88434418f, 1.89457598f, 1.90486334f,
    1.91520656f, 1.92560594f, 1.93606179f, 1.94657442f, 1.95714412f, 1.96777122f, 1.97845603f, 1.98919885f,
    2.0f,
};

fluid_real_t
fluid_fast_exp2(fluid_real_t x)
{
    union { uint32_t u; fluid_real_t f; } scale;
    int n;
    fluid_real_t f, frac;
    unsigned int idx;

    if(x < -126.0f)
    {
        x = -126.0f;
    }
    else if(x > 127.0f)
    {
        x = 127.0f;
    }

    n = (int)x;
    f = x - (fluid_real_t)n;

    if(f < 0.0f)
    {
        f += 1.0f;
        n -= 1;
    }

    frac = f * (fluid_real_t)FLUID_POW2_TAB_SIZE;
    idx = (unsigned int)frac;

    if(idx >= FLUID_POW2_TAB_SIZE)
    {
        idx = FLUID_POW2_TAB_SIZE - 1;
    }

    frac -= (fluid_real_t)idx;
    scale.u = (uint32_t)(n + 127) << 23;

    return scale.f * (fluid_pow2_frac_tab[idx]
                      + frac * (fluid_pow2_frac_tab[idx + 1] - fluid_pow2_frac_tab[idx]));
}

fluid_real_t
fluid_fast_pow10(fluid_real_t x)
{
    return fluid_fast_exp2(x * FLUID_LOG2_10);
}

/*
 * Converts absolute cents to Hertz
 * 
 * As per sfspec section 9.3:
 * 
 * ABSOLUTE CENTS - An absolute logarithmic measure of frequency based on a
 * reference of MIDI key number scaled by 100.
 * A cent is 1/1200 of an octave [which is the twelve hundredth root of two],
 * and value 6900 is 440 Hz (A-440).
 * 
 * Implemented below basically is the following:
 *   440 * 2^((cents-6900)/1200)
 * = 440 * 2^((int)((cents-6900)/1200)) * 2^(((int)cents-6900)%1200))
 * = 2^((int)((cents-6900)/1200)) * (440 * 2^(((int)cents-6900)%1200)))
 *                                  ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
 *                           This second factor is stored in the lookup table.
 *
 * The first factor can be implemented with a fast shift when the exponent
 * is always an int. This is the case when using 440/2^6 Hz rather than 440Hz
 * reference.
 */
fluid_real_t
fluid_ct2hz_real(fluid_real_t cents)
{
    fluid_real_t mult;
    int fac, rem;
    int icents = (int)cents;

    // Offset the input argument by 300 cents, so that if cents==6900 +300 gives 7200 cents,
    // which is nicely divisible by 1200 and yields 2^6, which just perfectly matches the
    // 440/2^6 Hz reference value of our lookup table. Magic.
    icents += 300u;

    // don't use stdlib div() here, it turned out have poor performance
    fac = icents / 1200;

    // Calculating the modulo of negative numbers is implementation-defined behavior in C!
    // So make sure all these calculations are unsigned!
    if(icents < 0)
    {
        rem = -(signed)(((unsigned)-icents) % 1200u);
    }
    else
    {
        rem = (signed)((unsigned)icents) % 1200u;
    }

    // Handle negative remainder values
    if (rem < 0)
    {
        // Bump rem back into positive range so that it fits our lookup table indexing below
        rem += 1200;
        // Since we've bumped the reminder up by a whole, we need to decrement the factor
        --fac;
    }

    // Compute the first factor (mult) using powers of two
    if (fac >= 0)
    {
        // Think of "mult" as the factor that we multiply (440/2^6)Hz with,
        // or in other words mult is the "first factor" of the above
        // functions comment.
        //
        // Assuming sizeof(uint)==4 this will give us a maximum range of
        // 32 * 1200cents - 300cents == 38100 cents == 29,527,900,160 Hz
        // which is much more than ever needed. For bigger values, just
        // safely wrap around (the & is just a replacement for the quick
        // modulo operation % 32).
        mult = 1u << (fac & (sizeof(unsigned int)*8u - 1u));

        // don't use ldexp() either (poor performance)
        return mult * fluid_ct2hz_tab[rem];
    }
    else
    {
        // Same mult calculation as for positive case, but here we need to take the inverse of it.
        // We could do:
        // mult = 1.0 / fast_shift
        // return mult * lookuptable
        // instead, already multiply in the lookup table here, do the division and save the multiplication
        mult = fluid_ct2hz_tab[rem] / (fluid_real_t)(1u << ((-fac) & (sizeof(unsigned int) * 8u - 1u)));
        return mult;
    }
}

/*
 * fluid_ct2hz
 */
fluid_real_t
fluid_ct2hz(fluid_real_t cents)
{
    /* Filter fc limit: SF2.01 page 48 # 8 */
    if(cents >= 13500)
    {
        cents = 13500;             /* 20 kHz */
    }
    else if(cents < 1500)
    {
        cents = 1500;              /* 20 Hz */
    }

    return fluid_ct2hz_real(cents);
}

/*
 * fluid_cb2amp
 *
 * in: a value between 0 and 1440, 0 is no attenuation
 * out: a value between 1 and 0
 */
fluid_real_t
fluid_cb2amp(fluid_real_t cb)
{
    /*
     * cb: an attenuation in 'centibels' (1/10 dB)
     * SF2.01 page 49 # 48 limits it to 144 dB.
     * 96 dB is reasonable for 16 bit systems, 144 would make sense for 24 bit.
     */

    /* minimum attenuation: 0 dB */
    if(FLUID_UNLIKELY(cb < 0))
    {
        /* Issue #1374: it seems that by using modLfoToVolEnv, the attenuation can become negative and
         * therefore the signal needs to be amplified.
         * In such a rare case, calculate the attenuation on the fly.
         *
         * This behavior is backed by the spec saying:
         * modLfoToVolume: "A positive number indicates a positive LFO excursion increases volume;
         * a negative number indicates a positive excursion decreases volume.
         * [...] For example, a value of 100 indicates that the volume will first rise ten dB, then fall ten dB."
         *
         * And in order to rise, a negative attenuation must be permitted.
         */
        return fluid_fast_pow10(cb / -200.0f);
    }

    if(cb >= FLUID_CB_AMP_SIZE)
    {
        return 0.0;
    }

    return fluid_cb2amp_tab[(int) cb];
}

/*
 * fluid_tc2sec_delay
 */
fluid_real_t
fluid_tc2sec_delay(fluid_real_t tc)
{
    /* SF2.01 section 8.1.2 items 21, 23, 25, 33
     * SF2.01 section 8.1.3 items 21, 23, 25, 33
     *
     * The most negative number indicates a delay of 0. Range is limited
     * from -12000 to 5000 */
    if(tc <= -32768.0f)
    {
        return (fluid_real_t) 0.0f;
    };

    if(tc < -12000.f)
    {
        tc = (fluid_real_t) -12000.0f;
    }

    if(tc > 5000.0f)
    {
        tc = (fluid_real_t) 5000.0f;
    }

    return fluid_tc2sec(tc);
}

/*
 * fluid_tc2sec_attack
 */
fluid_real_t
fluid_tc2sec_attack(fluid_real_t tc)
{
    /* SF2.01 section 8.1.2 items 26, 34
     * SF2.01 section 8.1.3 items 26, 34
     * The most negative number indicates a delay of 0
     * Range is limited from -12000 to 8000 */
    if(tc <= -32768.f)
    {
        return (fluid_real_t) 0.f;
    };

    if(tc < -12000.f)
    {
        tc = (fluid_real_t) -12000.f;
    };

    if(tc > 8000.f)
    {
        tc = (fluid_real_t) 8000.f;
    };

    return fluid_tc2sec(tc);
}

/*
 * fluid_tc2sec
 */
fluid_real_t
fluid_tc2sec(fluid_real_t tc)
{
    /* No range checking here! 2^(tc/1200) via table + bit exponent. */
    return fluid_fast_exp2(tc * (1.0f / 1200.0f));
}

/*
 * fluid_sec2tc
 * 
 * seconds to timecents
 */
fluid_real_t
fluid_sec2tc(fluid_real_t sec)
{
    fluid_real_t res;
    if(sec <= 0)
    {
        // would require a complex solution of fluid_tc2sec(), but this is real-only
        return -32768.f;
    }
    
    res = (1200.f / M_LN2) * FLUID_LOGF(sec);
    if(res < -32768.f)
    {
        res = -32768.f;
    }
    return res;
}

/*
 * fluid_tc2sec_release
 */
fluid_real_t
fluid_tc2sec_release(fluid_real_t tc)
{
    /* SF2.01 section 8.1.2 items 30, 38
     * SF2.01 section 8.1.3 items 30, 38
     * No 'most negative number' rule here!
     * Range is limited from -12000 to 8000 */
    if(tc <= -32768.f)
    {
        return (fluid_real_t) 0.f;
    };

    if(tc < -12000.f)
    {
        tc = (fluid_real_t) -12000.f;
    };

    if(tc > 8000.f)
    {
        tc = (fluid_real_t) 8000.f;
    };

    return fluid_tc2sec(tc);
}

/**
 * The inverse operation, converting from Hertz to cents
 */
fluid_real_t fluid_hz2ct(fluid_real_t f)
{
    return 6900.f + (1200.f / FLUID_M_LN2) * FLUID_LOGF(f / 440.0f);
}

/*
 * fluid_act2hz
 *
 * Convert from absolute cents to Hertz
 */
double
fluid_act2hz(double c)
{
    // do not use FLUID_POW, otherwise the unit tests will fail when compiled in single precision
    return 8.1757989156437073336828122976032719176391831357 * pow(2.f, c / 1200.f);
}

/*
 * fluid_pan
 */
fluid_real_t
fluid_pan(fluid_real_t c, int left)
{
    if(left)
    {
        c = -c;
    }

    if(c <= -500.f)
    {
        return (fluid_real_t) 0.f;
    }
    else if(c >= 500.f)
    {
        return (fluid_real_t) 1.f;
    }
    else
    {
        return fluid_pan_tab[(int)(c) + 500];
    }
}

/*
 * Return the amount of attenuation based on the balance for the specified
 * channel. If balance is negative (turned toward left channel, only the right
 * channel is attenuated. If balance is positive, only the left channel is
 * attenuated.
 *
 * @params balance left/right balance, range [-960;960] in absolute centibels
 * @return amount of attenuation [0.0;1.0]
 */
fluid_real_t fluid_balance(fluid_real_t balance, int left)
{
    /* This is the most common case */
    if(balance == 0.f)
    {
        return 1.0f;
    }

    if((left && balance < 0.f) || (!left && balance > 0.f))
    {
        return 1.0f;
    }

    if(balance < 0.f)
    {
        balance = -balance;
    }

    return fluid_cb2amp(balance);
}

/*
 * fluid_concave
 */
fluid_real_t
fluid_concave(fluid_real_t val)
{
    int ival = (int)val;
    if(val < 0.f)
    {
        return 0.f;
    }
    else if (ival >= FLUID_VEL_CB_SIZE - 1)
    {
        return fluid_concave_tab[FLUID_VEL_CB_SIZE - 1];
    }

    return fluid_concave_tab[ival] + (fluid_concave_tab[ival + 1] - fluid_concave_tab[ival]) * (val - ival);
}

/*
 * fluid_convex
 */
fluid_real_t
fluid_convex(fluid_real_t val)
{
    int ival = (int)val;
    if(val < 0.f)
    {
        return 0.f;
    }
    else if (ival >= FLUID_VEL_CB_SIZE - 1)
    {
        return fluid_convex_tab[FLUID_VEL_CB_SIZE - 1];
    }

    // interpolation between convex steps: fixes bad sounds with modenv and filter cutoff
    return fluid_convex_tab[ival] + (fluid_convex_tab[ival + 1] - fluid_convex_tab[ival]) * (val - ival);
}

