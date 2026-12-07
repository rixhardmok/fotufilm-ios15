// iOS 15 (arm64) 纯 CPU AOT C-ABI 封装层。
// 接入全部 14 个纯 CPU Halide 内核（主显影/印相/直通 + Layered Transport + 负片扫描 + 三色分色），
// 显式关闭 Metal（fotufilm_halide_metal_available() 返回 0），且不依赖 Metal.framework。

#include "fotufilm_halide_ios_cpu_develop.h"
#include "fotufilm_halide_ios_cpu_print.h"
#include "fotufilm_halide_ios_cpu_print_reversal.h"
#include "fotufilm_halide_ios_cpu_print_monochrome.h"
#include "fotufilm_halide_ios_cpu_print_reversal_monochrome.h"
#include "fotufilm_halide_ios_cpu_plain.h"
#include "fotufilm_halide_ios_cpu_plain_monochrome.h"
#include "fotufilm_halide_ios_cpu_transport.h"
#include "fotufilm_halide_ios_cpu_transport_scene.h"
#include "fotufilm_halide_ios_cpu_transport_domain.h"
#include "fotufilm_halide_ios_cpu_negative.h"
#include "fotufilm_halide_ios_cpu_scan_prepare.h"
#include "fotufilm_halide_ios_cpu_trichromatic_layer.h"
#include "fotufilm_halide_ios_cpu_trichromatic_merge.h"

#include <HalideBuffer.h>
#include <HalideRuntime.h>

#include "FotufilmFilmTileBuild.h"
#include "FotufilmHalide.h"
#include "FotufilmNegativeScan.h"
#include "FotufilmResolvedFrameParams.h"
#include "FotufilmTrichromaticMeasure.h"
#include "Pipeline/FilmTileStore.h"
#include "TransportFrameAot.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>

using Halide::Runtime::Buffer;

namespace {

using FilmTileStore = fotufilm::BasicFilmTileStore<Buffer<float>>;

constexpr int kLutDimension = 33;
constexpr int kLutValueCount = kLutDimension * kLutDimension * kLutDimension * 4;

// 安装可恢复的 Halide 错误处理器，避免运行期异常直接 abort 整个 iOS 进程。
void ensure_error_handler() {
    static const auto installed = []() {
        halide_set_error_handler([](void *, const char *message) {
            std::fprintf(stderr, "Fotufilm Halide iOS CPU runtime error: %s\n", message);
        });
        return true;
    }();
    (void)installed;
}

bool valid_donor_count(const float *configuration, int32_t feature_mask) {
    if ((feature_mask & FOTUFILM_FRAME_DONOR_LAYER) == 0) return true;
    if ((feature_mask & (FOTUFILM_FRAME_NO_FILM | FOTUFILM_FRAME_DENSITY_IN | FOTUFILM_FRAME_LIGHT_OUT)) != 0)
        return true;
    const float count = configuration[FOTUFILM_CONFIG_DONOR_COUNT];
    return std::isfinite(count) && count >= 0.0f && int32_t(count) <= 1;
}

int run_develop(const float *input_r, const float *input_g, const float *input_b,
                Buffer<float> &density, int32_t width, int32_t height,
                const float *configuration, const float *exposure_lut,
                int32_t feature_mask, uint32_t seed,
                int32_t origin_x, int32_t origin_y,
                const float *additional_exposure = nullptr) {
    ensure_error_handler();
    Buffer<float> red(const_cast<float *>(input_r), width, height);
    Buffer<float> green(const_cast<float *>(input_g), width, height);
    Buffer<float> blue(const_cast<float *>(input_b), width, height);
    Buffer<float> config(const_cast<float *>(configuration),
                         FOTUFILM_FRAME_CONFIGURATION_COUNT);
    Buffer<float> exposure(const_cast<float *>(exposure_lut), kLutValueCount);

    fotufilm::ResolvedFrameParams resolved(configuration, width, height, seed,
        (feature_mask & FOTUFILM_FRAME_REVERSAL) != 0, origin_x, origin_y);
    const int32_t monochrome = (feature_mask & FOTUFILM_FRAME_MONOCHROME) != 0;
    bool film_on = false;
    Buffer<float> film_tiles = FilmTileStore::shared().tiles_for(configuration, film_on);

    static float zero[4] = {};
    auto extra = Buffer<float>::make_interleaved(
        additional_exposure ? const_cast<float *>(additional_exposure) : zero,
        additional_exposure ? width : 1, additional_exposure ? height : 1, 4);

    return fotufilm_halide_ios_cpu_develop(
        red, green, blue, config, exposure, width, height,
        resolved.mtf_sigma_0, resolved.mtf_sigma_1, resolved.mtf_sigma_2, resolved.mtf_luma_sigma,
        resolved.mtf_radius_0, resolved.mtf_radius_1, resolved.mtf_radius_2, resolved.mtf_luma_radius,
        resolved.halation_stride_0, resolved.halation_stride_1, resolved.halation_stride_2,
        resolved.halation_strided_radius_0, resolved.halation_strided_radius_1,
        resolved.halation_strided_radius_2,
        resolved.coupler_sigma, resolved.coupler_radius, resolved.adjacency_sigma, resolved.adjacency_radius,
        resolved.adjacency_secondary_sigma, resolved.adjacency_secondary_radius,
        resolved.fringe_sigma, resolved.fringe_radius,
        resolved.grain_sigma, resolved.grain_radius, resolved.grain_lambda, resolved.print_mtf_radius,
        seed, resolved.reversal, monochrome, origin_x, origin_y,
        int32_t(configuration[FOTUFILM_CONFIG_GRAIN_MODE]),
        resolved.mottle_radius, resolved.mottle_lambda,
        resolved.diffusion_stride_0, resolved.diffusion_stride_1, resolved.diffusion_stride_2,
        resolved.diffusion_strided_radius_0, resolved.diffusion_strided_radius_1,
        resolved.diffusion_strided_radius_2, feature_mask,
        film_tiles, film_on ? 1 : 0, extra, additional_exposure ? 1 : 0, density);
}

int run_print(Buffer<float> &density, Buffer<float> &result,
              const float *configuration, const float *film_lut,
              const float *paper_lut, int32_t feature_mask) {
    ensure_error_handler();
    Buffer<float> config(const_cast<float *>(configuration),
                         FOTUFILM_FRAME_CONFIGURATION_COUNT);
    Buffer<float> film(const_cast<float *>(film_lut), kLutValueCount);
    Buffer<float> paper(const_cast<float *>(paper_lut), kLutValueCount);
    const bool reversal = (feature_mask & FOTUFILM_FRAME_REVERSAL) != 0;
    const bool monochrome = (feature_mask & FOTUFILM_FRAME_MONOCHROME) != 0;
    if (reversal && monochrome) {
        return fotufilm_halide_ios_cpu_print_reversal_monochrome(
            density, config, film, paper, result);
    }
    if (reversal) {
        return fotufilm_halide_ios_cpu_print_reversal(
            density, config, film, paper, result);
    }
    if (monochrome) {
        return fotufilm_halide_ios_cpu_print_monochrome(
            density, config, film, paper, result);
    }
    return fotufilm_halide_ios_cpu_print(density, config, film, paper, result);
}

int run_plain(const float *input_r, const float *input_g, const float *input_b,
              Buffer<float> &result, int32_t width, int32_t height,
              const float *configuration, int32_t origin_x, int32_t origin_y,
              int32_t feature_mask) {
    ensure_error_handler();
    Buffer<float> red(const_cast<float *>(input_r), width, height);
    Buffer<float> green(const_cast<float *>(input_g), width, height);
    Buffer<float> blue(const_cast<float *>(input_b), width, height);
    Buffer<float> config(const_cast<float *>(configuration),
                         FOTUFILM_FRAME_CONFIGURATION_COUNT);
    const bool monochrome = (feature_mask & FOTUFILM_FRAME_MONOCHROME) != 0;
    if (monochrome) {
        return fotufilm_halide_ios_cpu_plain_monochrome(
            red, green, blue, config, origin_x, origin_y, result);
    }
    return fotufilm_halide_ios_cpu_plain(
        red, green, blue, config, origin_x, origin_y, result);
}

int32_t process_tile_output(
    const float *input_r, const float *input_g, const float *input_b,
    float *output_r, float *output_g, float *output_b,
    int32_t width, int32_t height, int32_t output_width, int32_t output_height,
    int32_t origin_x, int32_t origin_y, int32_t interior_left, int32_t interior_top,
    int32_t interior_width, int32_t interior_height,
    const float *configuration, const float *exposure_lut,
    const float *film_output_lut, const float *paper_output_lut,
    int32_t lut_dimension, int32_t feature_mask, uint32_t seed,
    const float *additional_record_exposure, bool compact_output) {
    const int32_t unsupported_tile = FOTUFILM_FRAME_DENSITY_IN | FOTUFILM_FRAME_RECORD_EXPOSURE_IN
        | FOTUFILM_FRAME_LIGHT_OUT | FOTUFILM_FRAME_TEXTURE | FOTUFILM_FRAME_ENCODE_OUT
        | FOTUFILM_FRAME_OUTPUT_LINEAR | FOTUFILM_FRAME_OUTPUT_POWER | FOTUFILM_FRAME_OUTPUT_LOG;
    if (!input_r || !input_g || !input_b || !output_r || !output_g || !output_b ||
        !configuration || !exposure_lut || !film_output_lut ||
        !paper_output_lut || width <= 0 || height <= 0 ||
        output_width < width || output_height < height || origin_x < 0 || origin_y < 0 ||
        origin_x > output_width - width || origin_y > output_height - height ||
        interior_left < 0 || interior_width <= 0 || interior_width > width ||
        interior_left > width - interior_width ||
        interior_top < 0 || interior_height <= 0 || interior_height > height ||
        interior_top > height - interior_height ||
        lut_dimension != kLutDimension ||
        (feature_mask & unsupported_tile) != 0 ||
        !valid_donor_count(configuration, feature_mask)) {
        return -1;
    }

    if (additional_record_exposure) {
        const int32_t unsupported = FOTUFILM_FRAME_NO_FILM | FOTUFILM_FRAME_DENSITY_IN
            | FOTUFILM_FRAME_RECORD_EXPOSURE_IN | FOTUFILM_FRAME_LIGHT_OUT | FOTUFILM_FRAME_TEXTURE;
        if (feature_mask & unsupported) return -1;
        for (int64_t i = 0; i < int64_t(width) * height * 4; ++i) {
            if (!std::isfinite(additional_record_exposure[i]) || additional_record_exposure[i] < 0) {
                return -1;
            }
        }
    }

    Buffer<float> result(interior_width, interior_height, 3);
    result.translate(0, interior_left);
    result.translate(1, interior_top);

    int error = 0;
    if ((feature_mask & FOTUFILM_FRAME_NO_FILM) != 0) {
        error = run_plain(input_r, input_g, input_b, result, width, height,
                          configuration, origin_x, origin_y, feature_mask);
    } else if ((feature_mask & FOTUFILM_FRAME_DENSITY_OUT) != 0) {
        Buffer<float> density(width, height, 3);
        const int32_t film_only = feature_mask & ~FOTUFILM_FRAME_PRINT_MTF;
        error = run_develop(input_r, input_g, input_b, density, width, height,
                            configuration, exposure_lut, film_only, seed,
                            origin_x, origin_y, additional_record_exposure);
        if (error) return error;
        for (int channel = 0; channel < 3; ++channel) {
            for (int row = 0; row < interior_height; ++row) {
                const int y = interior_top + row;
                std::memcpy(&result(interior_left, y, channel),
                            &density(interior_left, y, channel),
                            static_cast<size_t>(interior_width) * sizeof(float));
            }
        }
    } else {
        Buffer<float> density(width, height, 3);
        error = run_develop(input_r, input_g, input_b, density, width, height,
                            configuration, exposure_lut, feature_mask, seed,
                            origin_x, origin_y, additional_record_exposure);
        if (error) return error;
        error = run_print(density, result, configuration, film_output_lut,
                          paper_output_lut, feature_mask);
    }
    if (error) return error;

    float *destination[3] = {output_r, output_g, output_b};
    for (int channel = 0; channel < 3; ++channel) {
        for (int row = 0; row < interior_height; ++row) {
            const float *source = &result(interior_left, interior_top + row, channel);
            const int64_t target = compact_output
                ? static_cast<int64_t>(row) * interior_width
                : static_cast<int64_t>(origin_y + interior_top + row) * output_width
                    + origin_x + interior_left;
            std::memcpy(destination[channel] + target, source,
                        static_cast<size_t>(interior_width) * sizeof(float));
        }
    }
    return 0;
}

}  // namespace

extern "C" int32_t fotufilm_halide_available(void) { return 1; }

// 纯 CPU AOT 构建：显式声明 Metal 后端不可用，防止调用方误切到未编译的 Metal 路径。
extern "C" int32_t fotufilm_halide_metal_available(void) { return 0; }

extern "C" int32_t fotufilm_halide_set_film_tiles(int32_t id, const float *tiles,
                                                  int64_t count) {
    return FilmTileStore::shared().set(id, tiles, count) ? 0 : -1;
}

extern "C" int32_t fotufilm_halide_set_extra_donor_lut(int32_t, const float *lut,
                                                       int64_t count) {
    if (!lut || count == 0) return 0;
    return count == int64_t(kLutValueCount) ? -2 : -1;
}

extern "C" int32_t fotufilm_halide_develop(
    const float *input_r, const float *input_g, const float *input_b,
    float *output_r, float *output_g, float *output_b,
    int32_t width, int32_t height, const float *configuration,
    const float *exposure_lut, int32_t lut_dimension,
    int32_t feature_mask, uint32_t seed) {
    if (!input_r || !input_g || !input_b || !output_r || !output_g || !output_b ||
        !configuration || !exposure_lut || width <= 0 || height <= 0 ||
        lut_dimension != kLutDimension) {
        return -1;
    }
    Buffer<float> density(width, height, 3);
    const int32_t film_only = feature_mask & ~FOTUFILM_FRAME_PRINT_MTF;
    if (!valid_donor_count(configuration, film_only)) return -1;
    const int error = run_develop(input_r, input_g, input_b, density, width, height,
                                  configuration, exposure_lut, film_only, seed, 0, 0);
    if (error) return error;
    const int64_t count = static_cast<int64_t>(width) * height;
    std::memcpy(output_r, density.data(), static_cast<size_t>(count) * sizeof(float));
    std::memcpy(output_g, density.data() + count, static_cast<size_t>(count) * sizeof(float));
    std::memcpy(output_b, density.data() + count * 2, static_cast<size_t>(count) * sizeof(float));
    return 0;
}

extern "C" int32_t fotufilm_halide_print(
    const float *input_r, const float *input_g, const float *input_b,
    float *output_r, float *output_g, float *output_b,
    int32_t width, int32_t height, const float *configuration,
    const float *film_output_lut, const float *paper_output_lut,
    int32_t lut_dimension, int32_t feature_mask) {
    if (!input_r || !input_g || !input_b || !output_r || !output_g || !output_b ||
        !configuration || !film_output_lut || !paper_output_lut ||
        width <= 0 || height <= 0 || lut_dimension != kLutDimension ||
        (feature_mask & FOTUFILM_FRAME_ENCODE_OUT) != 0) {
        return -1;
    }
    Buffer<float> density(width, height, 3);
    const int64_t count = static_cast<int64_t>(width) * height;
    std::memcpy(density.data(), input_r, static_cast<size_t>(count) * sizeof(float));
    std::memcpy(density.data() + count, input_g, static_cast<size_t>(count) * sizeof(float));
    std::memcpy(density.data() + count * 2, input_b, static_cast<size_t>(count) * sizeof(float));
    Buffer<float> result(width, height, 3);
    const int error = run_print(density, result, configuration, film_output_lut,
                                paper_output_lut, feature_mask);
    if (error) return error;
    std::memcpy(output_r, result.data(), static_cast<size_t>(count) * sizeof(float));
    std::memcpy(output_g, result.data() + count, static_cast<size_t>(count) * sizeof(float));
    std::memcpy(output_b, result.data() + count * 2, static_cast<size_t>(count) * sizeof(float));
    return 0;
}

extern "C" int32_t fotufilm_halide_process(
    const float *input_r, const float *input_g, const float *input_b,
    float *output_r, float *output_g, float *output_b,
    int32_t width, int32_t height, const float *configuration,
    const float *exposure_lut, const float *film_output_lut,
    const float *paper_output_lut, int32_t lut_dimension,
    int32_t feature_mask, uint32_t seed) {
    return fotufilm_halide_process_strip(
        input_r, input_g, input_b, output_r, output_g, output_b, width, height,
        width, height, 0, 0, 0, height, configuration, exposure_lut,
        film_output_lut, paper_output_lut, lut_dimension, feature_mask, seed);
}

extern "C" int32_t fotufilm_halide_process_strip(
    const float *input_r, const float *input_g, const float *input_b,
    float *output_r, float *output_g, float *output_b,
    int32_t width, int32_t height, int32_t output_width, int32_t output_height,
    int32_t origin_x, int32_t origin_y, int32_t interior_top,
    int32_t interior_height,
    const float *configuration, const float *exposure_lut,
    const float *film_output_lut, const float *paper_output_lut,
    int32_t lut_dimension, int32_t feature_mask, uint32_t seed) {
    return fotufilm_halide_process_tile(
        input_r, input_g, input_b, output_r, output_g, output_b,
        width, height, output_width, output_height, origin_x, origin_y,
        0, interior_top, width, interior_height, configuration, exposure_lut,
        film_output_lut, paper_output_lut, lut_dimension, feature_mask, seed);
}

extern "C" int32_t fotufilm_halide_process_tile(
    const float *input_r, const float *input_g, const float *input_b,
    float *output_r, float *output_g, float *output_b,
    int32_t width, int32_t height, int32_t output_width, int32_t output_height,
    int32_t origin_x, int32_t origin_y, int32_t interior_left, int32_t interior_top,
    int32_t interior_width, int32_t interior_height,
    const float *configuration, const float *exposure_lut,
    const float *film_output_lut, const float *paper_output_lut,
    int32_t lut_dimension, int32_t feature_mask, uint32_t seed) {
    return fotufilm_halide_process_tile_with_exposure(
        input_r, input_g, input_b, output_r, output_g, output_b,
        width, height, output_width, output_height, origin_x, origin_y,
        interior_left, interior_top, interior_width, interior_height,
        configuration, exposure_lut, film_output_lut, paper_output_lut,
        lut_dimension, feature_mask, seed, nullptr);
}

extern "C" int32_t fotufilm_halide_process_tile_with_exposure(
    const float *input_r, const float *input_g, const float *input_b,
    float *output_r, float *output_g, float *output_b,
    int32_t width, int32_t height, int32_t output_width, int32_t output_height,
    int32_t origin_x, int32_t origin_y, int32_t interior_left, int32_t interior_top,
    int32_t interior_width, int32_t interior_height,
    const float *configuration, const float *exposure_lut,
    const float *film_output_lut, const float *paper_output_lut,
    int32_t lut_dimension, int32_t feature_mask, uint32_t seed,
    const float *additional_record_exposure) {
    return process_tile_output(
        input_r, input_g, input_b, output_r, output_g, output_b,
        width, height, output_width, output_height, origin_x, origin_y,
        interior_left, interior_top, interior_width, interior_height,
        configuration, exposure_lut, film_output_lut, paper_output_lut,
        lut_dimension, feature_mask, seed, additional_record_exposure, false);
}

extern "C" int32_t fotufilm_halide_process_region(
    const float *input_r, const float *input_g, const float *input_b,
    float *output_r, float *output_g, float *output_b,
    int32_t width, int32_t height, int32_t output_width, int32_t output_height,
    int32_t origin_x, int32_t origin_y, int32_t interior_left, int32_t interior_top,
    int32_t interior_width, int32_t interior_height,
    const float *configuration, const float *exposure_lut,
    const float *film_output_lut, const float *paper_output_lut,
    int32_t lut_dimension, int32_t feature_mask, uint32_t seed,
    const float *additional_record_exposure) {
    const int32_t unsupported = FOTUFILM_FRAME_NO_FILM | FOTUFILM_FRAME_DENSITY_IN
        | FOTUFILM_FRAME_DENSITY_OUT | FOTUFILM_FRAME_RECORD_EXPOSURE_IN
        | FOTUFILM_FRAME_LIGHT_OUT | FOTUFILM_FRAME_TEXTURE | FOTUFILM_FRAME_ENCODE_OUT
        | FOTUFILM_FRAME_OUTPUT_LINEAR | FOTUFILM_FRAME_OUTPUT_POWER | FOTUFILM_FRAME_OUTPUT_LOG;
    if (feature_mask & unsupported) return -1;
    return process_tile_output(
        input_r, input_g, input_b, output_r, output_g, output_b,
        width, height, output_width, output_height, origin_x, origin_y,
        interior_left, interior_top, interior_width, interior_height,
        configuration, exposure_lut, film_output_lut, paper_output_lut,
        lut_dimension, feature_mask, seed, additional_record_exposure, true);
}

// ---------------------------------------------------------------------------
// 负片扫描、三色分色扫描、Layered Transport（纯 CPU AOT）与回退桩
// ---------------------------------------------------------------------------

extern "C" int32_t fotufilm_negative_scan(const float *in, float *out, int32_t w, int32_t h,
                                          const float *p, int32_t backend) {
    ensure_error_handler();
    if (!in || !out || !p || w < 1 || h < 1 || w > 40000 || h > 40000
        || int64_t(w) * h > 150000000 || backend != 0) {
        return -1;
    }
    for (int c = 0; c < 3; ++c) {
        if (!std::isfinite(p[c]) || !std::isfinite(p[c + 3]) || p[c] < 0 || p[c + 3] < p[c]) {
            return -1;
        }
    }
    if (!std::isfinite(p[6]) || p[6] < 0.1f || p[6] > 2.0f || !std::isfinite(p[7])) return -1;
    Buffer<float> input(const_cast<float *>(in), w, h, 3), output(out, w, h, 3);
    Buffer<float> params(const_cast<float *>(p), 8);
    return fotufilm_halide_ios_cpu_negative(input, params, output);
}

extern "C" int32_t fotufilm_scan_prepare(const float *in, float *out, int32_t w, int32_t h,
                                         const float *light, int32_t lw, int32_t lh,
                                         const float *p) {
    ensure_error_handler();
    if (!in || !out || !p || w < 1 || h < 1 || w > 40000 || h > 40000
        || int64_t(w) * h > 150000000) {
        return -1;
    }
    for (int i = 0; i < FOTUFILM_SCAN_PREPARE_PARAMETERS; ++i) {
        if (!std::isfinite(p[i])) return -1;
    }
    const bool lit = p[0] > 0.5f;
    if (lit && (!light || lw < 1 || lh < 1 || lw > 4096 || lh > 4096)) return -1;
    static const float none[3] = {1, 1, 1};
    auto input = Buffer<float>::make_interleaved(const_cast<float *>(in), w, h, 4);
    auto output = Buffer<float>::make_interleaved(out, w, h, 4);
    auto cells = Buffer<float>::make_interleaved(
        const_cast<float *>(lit ? light : none), lit ? lw : 1, lit ? lh : 1, 3);
    Buffer<float> params(const_cast<float *>(p), FOTUFILM_SCAN_PREPARE_PARAMETERS);
    return fotufilm_halide_ios_cpu_scan_prepare(input, cells, params, output);
}

extern "C" int32_t fotufilm_trichromatic_layer(const float *rgba, int32_t w, int32_t h,
                                               const float colour[3], float *layer) {
    ensure_error_handler();
    float weights[3];
    if (!rgba || !layer || !fotufilm::trichromatic::valid_size(w, h)
        || !fotufilm::trichromatic::layer_weights(colour, weights)) {
        return -1;
    }
    auto input = Buffer<float>::make_interleaved(const_cast<float *>(rgba), w, h, 4);
    Buffer<float> output(layer, w, h), params(weights, 3);
    return fotufilm_halide_ios_cpu_trichromatic_layer(input, params, output);
}

extern "C" int32_t fotufilm_trichromatic_merge(const float *red, const float *green,
                                               const float *blue, int32_t w, int32_t h,
                                               const float green_affine[6],
                                               const float blue_affine[6], uint8_t *file,
                                               int64_t size) {
    ensure_error_handler();
    float p[15];
    if (!fotufilm::trichromatic::merge_header(red, green, blue, w, h, green_affine, blue_affine,
                                               file, size, p)) {
        return -1;
    }
    Buffer<float> r(const_cast<float *>(red), w, h), g(const_cast<float *>(green), w, h),
        b(const_cast<float *>(blue), w, h), params(p, 15);
    auto output = Buffer<uint16_t>::make_interleaved(
        reinterpret_cast<uint16_t *>(file + fotufilm::trichromatic::pixel_offset(h)), w, h, 3);
    return fotufilm_halide_ios_cpu_trichromatic_merge(r, g, b, params, output);
}

extern "C" int32_t fotufilm_transport_available(int32_t backend) {
    return backend == 0 ? 1 : 0;
}

extern "C" int32_t fotufilm_transport_component(
    const float *exposure, float *accumulated, int32_t width, int32_t height, int32_t channels,
    const float *stencils, int32_t backend) {
    ensure_error_handler();
    if (int32_t status = fotufilm_transport_validate(exposure, accumulated, width, height, channels,
                                                     stencils, backend)) {
        return status;
    }
    if (backend != 0) return -3;
    int32_t r[FOTUFILM_TRANSPORT_LEVELS];
    for (int l = 0; l < FOTUFILM_TRANSPORT_LEVELS; ++l) r[l] = int32_t(stencils[l]);
    Buffer<float> input(const_cast<float *>(exposure), width, height, channels);
    Buffer<float> sum(accumulated, width, height, channels);
    Buffer<float> table(const_cast<float *>(stencils), FOTUFILM_TRANSPORT_TABLE_FLOATS);
    Buffer<float> output(width, height, channels);
    const int status = fotufilm_halide_ios_cpu_transport(
        input, sum, table, r[0], r[1], r[2], r[3], r[4], r[5],
        r[6], r[7], r[8], r[9], r[10], r[11], r[12], output);
    if (!status) std::copy_n(output.data(), int64_t(width) * height * channels, accumulated);
    return status;
}

extern "C" fotufilm_transport_frame *fotufilm_transport_frame_begin(
    const float *scene, const float *configuration, float *sum, int32_t width, int32_t height,
    int32_t channels, int32_t backend) {
    ensure_error_handler();
    if (backend != 0) return nullptr;
    return fotufilm::transport_frame::begin(
        fotufilm_halide_ios_cpu_transport_domain,
        fotufilm_halide_ios_cpu_transport_scene,
        nullptr, scene, configuration, sum, width, height, channels);
}

extern "C" int32_t fotufilm_transport_frame_add(fotufilm_transport_frame *frame,
                                                const float *configuration,
                                                const float *exposure_lut, const float *stencils) {
    return fotufilm::transport_frame::add(frame, configuration, exposure_lut, stencils);
}

extern "C" int32_t fotufilm_transport_frame_finish(fotufilm_transport_frame *frame, int32_t deliver) {
    return fotufilm::transport_frame::finish(frame, deliver);
}

extern "C" int32_t fotufilm_transport_metal_buffers_available(void) { return 0; }

extern "C" fotufilm_transport_frame *fotufilm_transport_frame_begin_metal(
    uint64_t, const float *, uint64_t, int32_t, int32_t, int32_t) {
    return nullptr;
}

// 颗粒 tile 构建与单平面高斯模糊：无 Halide JIT 编译器时返回错误码，由 Swift 纯 CPU 参考路径接管。
extern "C" int32_t fotufilm_film_tile_build(int32_t, int32_t, int32_t, const float *, int32_t,
                                            const float *, const float *, int32_t, uint32_t,
                                            int32_t, float *) {
    return -3;
}

extern "C" int32_t fotufilm_halide_gaussian(
    const float *, float *, int32_t, int32_t, float, int32_t) {
    return -1;
}

extern "C" int32_t fotufilm_halide_approximate_gaussian(
    const float *, float *, int32_t, int32_t, int32_t) {
    return -1;
}
