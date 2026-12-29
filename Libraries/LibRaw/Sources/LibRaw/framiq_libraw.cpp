// Narrow C interface for FramIQ. Not part of LibRaw. MIT License, like the rest of FramIQ.
#include "include/framiq_libraw.h"
#include "libraw/libraw.h"
#include <cstring>
#include <memory>
#include <new>

namespace {
int orientation(int flip) { return flip == 3 ? 3 : flip == 5 ? 8 : flip == 6 ? 6 : 1; }

/// LibRaw reports errors as codes, but running out of memory can still throw.
template <typename Work> int guarded(const char *path, Work work) {
    try {
        // Too large for the stack of a background thread.
        auto raw = std::make_unique<LibRaw>();
        raw->imgdata.rawparams.max_raw_memory_mb = 4096;
        int code = raw->open_file(path);
        return code == LIBRAW_SUCCESS ? work(*raw) : code;
    } catch (const std::bad_alloc &) { return LIBRAW_UNSUFFICIENT_MEMORY;
    } catch (...) { return LIBRAW_UNSPECIFIED_ERROR; }
}

int take(libraw_processed_image_t *image, int code, FIRawData *data) {
    if (!image) return code ? code : LIBRAW_UNSPECIFIED_ERROR;
    data->handle = image;
    data->bytes = image->data;
    data->length = image->data_size;
    data->width = image->width;
    data->height = image->height;
    return LIBRAW_SUCCESS;
}
}

int fi_raw_info(const char *path, FIRawInfo *info) {
    memset(info, 0, sizeof *info);
    return guarded(path, [&](LibRaw &raw) {
        const auto &d = raw.imgdata;
        strlcpy(info->make, d.idata.make, sizeof info->make);
        strlcpy(info->model, d.idata.model, sizeof info->model);
        strlcpy(info->lens, d.lens.Lens[0] ? d.lens.Lens : d.lens.makernotes.Lens, sizeof info->lens);
        info->iso = d.other.iso_speed;
        info->shutter = d.other.shutter;
        info->aperture = d.other.aperture;
        info->focalLength = d.other.focal_len;
        info->capturedAt = d.other.timestamp;
        const bool turned = d.sizes.flip == 5 || d.sizes.flip == 6;
        info->width = turned ? d.sizes.height : d.sizes.width;
        info->height = turned ? d.sizes.width : d.sizes.height;
        return (int)LIBRAW_SUCCESS;
    });
}

int fi_raw_jpeg(const char *path, FIRawData *data) {
    memset(data, 0, sizeof *data);
    return guarded(path, [&](LibRaw &raw) {
        int code = raw.unpack_thumb();
        if (code) return code;
        auto image = raw.dcraw_make_mem_thumb(&code);
        if (image && image->type != LIBRAW_IMAGE_JPEG) {
            LibRaw::dcraw_clear_mem(image);
            return (int)LIBRAW_UNSUPPORTED_THUMBNAIL;
        }
        data->orientation = orientation(raw.imgdata.sizes.flip);
        return take(image, code, data);
    });
}

int fi_raw_develop(const char *path, int half, FIRawData *data) {
    memset(data, 0, sizeof *data);
    return guarded(path, [&](LibRaw &raw) {
        auto &p = raw.imgdata.params;
        p.output_bps = 16;
        p.output_color = 8; // Rec. 2020
        p.gamm[0] = p.gamm[1] = 1;
        p.no_auto_bright = 1;
        p.use_camera_wb = 1;
        p.half_size = half;
        int code = raw.unpack();
        if (!code) code = raw.dcraw_process();
        if (code) return code;
        auto image = raw.dcraw_make_mem_image(&code);
        if (image && (image->colors != 3 || image->bits != 16)) {
            LibRaw::dcraw_clear_mem(image);
            return (int)LIBRAW_FILE_UNSUPPORTED;
        }
        data->orientation = 1;
        return take(image, code, data);
    });
}

void fi_raw_free(FIRawData *data) {
    if (data->handle) LibRaw::dcraw_clear_mem((libraw_processed_image_t *)data->handle);
    memset(data, 0, sizeof *data);
}

const char *fi_raw_message(int code) { return LibRaw::strerror(code); }
const char *fi_raw_version(void) { return LibRaw::version(); }
