// Narrow C interface for FramIQ. Not part of Lensfun. MIT License, like the rest of FramIQ.
#ifndef FRAMIQ_LENSFUN_H
#define FRAMIQ_LENSFUN_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct FILensDatabase FILensDatabase;
typedef struct FILens FILens;

FILensDatabase *_Nonnull fi_lens_database_new(void);
/// Adds one XML file. Not thread-safe; returns 0 if the file was read.
int fi_lens_database_add(FILensDatabase *_Nonnull database, const char *_Nonnull path);

/// The lens a photo was taken with, or NULL. Belongs to the database. Reading is thread-safe.
/// - cropFactor: of the sensor, 0 if unknown. Replaced by the value from the database for known cameras.
const FILens *_Nullable fi_lens_find(const FILensDatabase *_Nonnull database, const char *_Nonnull make, const char *_Nonnull model,
                                     const char *_Nonnull lens, float focalLength, float *_Nonnull cropFactor);
/// Name for display. Free with `free`.
char *_Nonnull fi_lens_name(const FILens *_Nonnull lens);

/// Fills a grid that covers the whole picture, row by row from the top left corner.
/// - positions: for each point x and y for red, green and blue: where the color is found in the uncorrected picture, in pixels.
/// - gains: for each point the factor that evens out dark corners.
/// Returns 1 for shape or color fringes, 2 for dark corners, 3 for both and 0 if nothing is known for this focal length.
int fi_lens_grid(const FILens *_Nonnull lens, float cropFactor, float focalLength, float aperture, int32_t width, int32_t height,
                 int32_t columns, int32_t rows, float *_Nonnull positions, float *_Nonnull gains);

#ifdef __cplusplus
}
#endif
#endif
