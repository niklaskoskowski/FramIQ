// Narrow C interface for FramIQ. Not part of LibRaw. MIT License, like the rest of FramIQ.
#ifndef FRAMIQ_LIBRAW_H
#define FRAMIQ_LIBRAW_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char make[64], model[64], lens[128];
    float iso, shutter, aperture, focalLength;
    /// Seconds since 1970 as if the camera clock ran in the Mac's time zone, 0 if unknown.
    int64_t capturedAt;
    /// Upright size.
    int32_t width, height;
} FIRawInfo;

/// Pixels or file contents. Free with `fi_raw_free`.
typedef struct {
    void *_Nullable handle;
    const uint8_t *_Nullable bytes;
    size_t length;
    int32_t width, height;
    /// Rotation to upright in EXIF numbers. Developed images are already upright.
    int32_t orientation;
} FIRawData;

/// All functions return 0 or a LibRaw error code.
int fi_raw_info(const char *_Nonnull path, FIRawInfo *_Nonnull info);
/// The largest JPEG inside the file.
int fi_raw_jpeg(const char *_Nonnull path, FIRawData *_Nonnull data);
/// Three 16-bit values per pixel, linear Rec. 2020, white balance of the camera.
/// - half: joins four sensor pixels to one, which is much faster.
int fi_raw_develop(const char *_Nonnull path, int half, FIRawData *_Nonnull data);
void fi_raw_free(FIRawData *_Nonnull data);
const char *_Nonnull fi_raw_message(int code);
const char *_Nonnull fi_raw_version(void);

#ifdef __cplusplus
}
#endif
#endif
