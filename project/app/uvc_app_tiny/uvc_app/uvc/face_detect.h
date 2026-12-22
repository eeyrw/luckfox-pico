// Face detection front-end based on RockIVA (RV1106 NPU).
// Keeps the latest normalized face boxes for the OSD overlay thread.

#ifndef __FACE_DETECT_H__
#define __FACE_DETECT_H__

#ifdef __cplusplus
extern "C" {
#endif

#include <stdint.h>
#include "uvc_mpi_config.h"

#define UVC_FACE_MAX_BOXES 16

typedef struct {
  int x1;
  int y1;
  int x2;
  int y2;
  int score;
} UvcFaceBox;

typedef struct {
  uint32_t seq;
  int count;
  UvcFaceBox boxes[UVC_FACE_MAX_BOXES];
} UvcFaceSnapshot;

// Start RockIVA detection and the VI NN-channel capture thread.
// Requires the NN VI channel to be configured and enabled first.
int face_detect_start(const UVC_MPI_CFG *cfg);
void face_detect_stop(void);
void face_detect_get_latest(UvcFaceSnapshot *snapshot);
int face_detect_is_running(void);

#ifdef __cplusplus
}
#endif

#endif
