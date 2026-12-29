// Narrow C interface for FramIQ. Not part of Lensfun. MIT License, like the rest of FramIQ.
#include "include/framiq_lensfun.h"
#include "lensfun.h"
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <set>

struct FILensDatabase {
    lfDatabase database;
    /// Searching writes scores into the shared lenses.
    mutable std::mutex search;
};
static const lfLens *lens(const FILens *lens) { return reinterpret_cast<const lfLens *>(lens); }

/// Focal lengths, apertures and version numbers in a name.
static std::set<int> numbers(const char *name) {
    std::set<int> result;
    for (const char *p = name; *p;) {
        if (*p < '0' || *p > '9') { p++; continue; }
        int whole = 0, tenths = 0;
        for (; *p >= '0' && *p <= '9' && whole < 100000; p++) whole = whole * 10 + (*p - '0');
        if ((*p == '.' || *p == ',') && p[1] >= '0' && p[1] <= '9') { tenths = p[1] - '0'; p += 2; }
        result.insert(whole * 10 + tenths);
    }
    return result;
}

FILensDatabase *fi_lens_database_new(void) { return new FILensDatabase; }
int fi_lens_database_add(FILensDatabase *database, const char *path) { return database->database.Load(path); }

const FILens *fi_lens_find(const FILensDatabase *database, const char *make, const char *model, const char *name, float focalLength, float *cropFactor) {
    std::lock_guard<std::mutex> guard(database->search);
    const lfCamera *camera = nullptr;
    // Exact, because the other search also accepts longer names: an unknown camera could get the sensor size of its bigger brother.
    if (auto cameras = *make && *model ? database->database.FindCameras(make, model) : nullptr) {
        camera = cameras[0];
        lf_free(cameras);
    }
    if (camera) *cropFactor = camera->CropFactor;
    if (*cropFactor <= 0) return nullptr;
    // Cameras with a built-in lens do not name it. Their mount in the database has exactly one.
    const bool isBuiltIn = !*name && camera && camera->Mount && camera->Mount[0] >= 'a' && camera->Mount[0] <= 'z';
    if (!*name && !isBuiltIn) return nullptr;
    // Not loose: a similar lens would bend the picture in a wrong way.
    auto lenses = database->database.FindLenses(camera, nullptr, isBuiltIn ? nullptr : name);
    const lfLens *best = nullptr;
    for (int i = 0; lenses && lenses[i]; i++) {
        const auto l = lenses[i];
        const bool fits = l->MinFocal <= 0 || (focalLength >= l->MinFocal * 0.97 && focalLength <= l->MaxFocal * 1.03);
        // Measured on a smaller sensor, the data says nothing about the corners.
        // The search accepts longer names as well, which can belong to another lens.
        if (!isBuiltIn && numbers(name) != numbers(l->Model)) continue;
        if (fits && l->CropFactor <= *cropFactor * 1.05 && (!best || l->Score > best->Score)) best = l;
    }
    lf_free(lenses);
    return reinterpret_cast<const FILens *>(best);
}

char *fi_lens_name(const FILens *l) {
    char text[256];
    const char *maker = lf_mlstr_get(lens(l)->Maker), *model = lf_mlstr_get(lens(l)->Model);
    if (maker && strncasecmp(model, maker, strlen(maker))) snprintf(text, sizeof text, "%s %s", maker, model);
    else snprintf(text, sizeof text, "%s", model);
    return strdup(text);
}

int fi_lens_grid(const FILens *l, float cropFactor, float focalLength, float aperture, int32_t width, int32_t height,
                 int32_t columns, int32_t rows, float *positions, float *gains) {
    lfModifier modifier(lens(l), cropFactor, width, height);
    // The distance is rarely known; 1000 m is Lensfun's own advice. Fisheye pictures stay fisheye pictures.
    const int done = modifier.Initialize(lens(l), LF_PF_F32, focalLength, aperture, 1000, 0, lens(l)->Type,
                                         LF_MODIFY_DISTORTION | LF_MODIFY_TCA | (aperture > 0 ? LF_MODIFY_VIGNETTING : 0) | LF_MODIFY_SCALE, false);
    const bool bends = done & (LF_MODIFY_DISTORTION | LF_MODIFY_TCA), brightens = done & LF_MODIFY_VIGNETTING;
    for (int row = 0; row < rows; row++) {
        for (int column = 0; column < columns; column++) {
            const float x = (float)column / (columns - 1) * (width - 1), y = (float)row / (rows - 1) * (height - 1);
            float *p = positions + (row * columns + column) * 6, *gain = gains + row * columns + column;
            if (!bends || !modifier.ApplySubpixelGeometryDistortion(x, y, 1, 1, p)) for (int i = 0; i < 6; i++) p[i] = i % 2 ? y : x;
            *gain = 1;
            if (brightens) modifier.ApplyColorModification(gain, p[2], p[3], 1, 1, LF_CR_1(INTENSITY), sizeof(float));
        }
    }
    return (bends ? 1 : 0) | (brightens ? 2 : 0);
}
