#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/dict.h>
#include <libavutil/rational.h>
#include <libavutil/pixdesc.h>
#include <libavutil/imgutils.h>
#include <libavutil/display.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/mastering_display_metadata.h>
#include <libswscale/swscale.h>

// Macros Swift cannot import.
static const int64_t QLALL_AV_NOPTS_VALUE = (int64_t)0x8000000000000000ULL;
static inline int qlall_averror_eagain(void) { return AVERROR(EAGAIN); }
