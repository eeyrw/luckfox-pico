#ifndef __UVC_RVE_STATS_H__
#define __UVC_RVE_STATS_H__

#ifdef __cplusplus
extern "C" {
#endif

#include <stdint.h>
#include "uvc_mpi_config.h"

#define UVC_RVE_HIST_BINS 256
#define UVC_RVE_HIST_BARS 32

typedef struct {
  uint32_t seq;
  uint32_t frame_count;
  uint32_t total_pixels;
  uint32_t mean;
  uint32_t bars[UVC_RVE_HIST_BARS];
  uint32_t bar_max;
  uint32_t rve_jobs;
  uint32_t last_cost_ms;
} UvcRveStatsSnapshot;

/*
 * Small-resolution VI channel -> RVE Hist -> latest snapshot.
 * The snapshot is consumed by osd.c and drawn as a histogram panel on the
 * UVC/VENC RGBA overlay.
 */
int rve_stats_start(const UVC_MPI_CFG *cfg);
void rve_stats_stop(void);
void rve_stats_get_latest(UvcRveStatsSnapshot *snapshot);
int rve_stats_is_running(void);

#ifdef __cplusplus
}
#endif

#endif /* __UVC_RVE_STATS_H__ */
