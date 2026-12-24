#ifndef __UVC_RVE_EFFECT_H__
#define __UVC_RVE_EFFECT_H__

#ifdef __cplusplus
extern "C" {
#endif

#include "uvc_mpi_config.h"

/*
 * Live camera RVE image effects:
 *   VI small/main user channel -> RVE operator chain -> RGBA RGN overlay.
 *
 * Modes (cfg->common_cfg.rve_effect or env UVC_RVE_EFFECT):
 *   off | sketch | neon | comic | thermal | dream | cycle
 */
int rve_effect_requested(const UVC_MPI_CFG *cfg);
int rve_effect_start(const UVC_MPI_CFG *cfg);
void rve_effect_stop(void);

#ifdef __cplusplus
}
#endif

#endif /* __UVC_RVE_EFFECT_H__ */
